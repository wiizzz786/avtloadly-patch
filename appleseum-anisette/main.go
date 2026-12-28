package main

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/andybalholm/brotli"
	"github.com/hyperion-cs/appleseum/applekit/internal/adi"
	"github.com/hyperion-cs/appleseum/applekit/internal/httpx"
	"golang.org/x/net/websocket"
	"howett.net/plist"
)

const (
	defaultClientInfo      = "<MacBookPro17,1> <Mac OS X;26.2.2;25C56> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
	defaultUserAgent       = "akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0"
	defaultRinfo           = "50660608"
	gsaUpstreamURL         = "https://gsa.apple.com/grandslam/GsService2"
	midStartProvisionURL   = "https://gsa.apple.com/grandslam/MidService/startMachineProvisioning"
	midFinishProvisionURL  = "https://gsa.apple.com/grandslam/MidService/finishMachineProvisioning"
	clientTTL              = 5 * time.Minute
	selfTestCacheTTL       = 10 * time.Second
	envelopeMagic          = "APSM"
	envelopeVersion        = 1
)

type cachedClient struct {
	client   *http.Client
	lastUsed time.Time
}

type selfTestResult struct {
	Status    string `json:"status"`
	Rinfo     string `json:"rinfo,omitempty"`
	ElapsedMs int64  `json:"elapsed_ms"`
	MidBytes  int    `json:"mid_bytes,omitempty"`
	OtpBytes  int    `json:"otp_bytes,omitempty"`
	Cached    bool   `json:"cached,omitempty"`
	Stage     string `json:"stage,omitempty"`
	Message   string `json:"message,omitempty"`
}

var (
	gsaMu      sync.Mutex
	gsaClients = map[string]*cachedClient{}

	rinfoMu        sync.RWMutex
	lastKnownRinfo string

	selfTestMu         sync.Mutex
	lastSelfTestAt     time.Time
	lastSelfTestResult *selfTestResult
)

func parseRinfoString(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	v, err := strconv.ParseUint(s, 10, 64)
	if err != nil || v == 0 {
		return ""
	}
	return strconv.FormatUint(v, 10)
}

func parseRinfoJSON(raw json.RawMessage) string {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return ""
	}
	var asStr string
	if err := json.Unmarshal(trimmed, &asStr); err == nil {
		return parseRinfoString(asStr)
	}
	var asNum json.Number
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	dec.UseNumber()
	if err := dec.Decode(&asNum); err == nil {
		return parseRinfoString(asNum.String())
	}
	return ""
}

func recordObservedRinfo(rinfo string) {
	clean := parseRinfoString(rinfo)
	if clean == "" {
		return
	}
	rinfoMu.Lock()
	prev := lastKnownRinfo
	lastKnownRinfo = clean
	rinfoMu.Unlock()
	if prev != clean {
		log.Printf("appleseum-adi: captured live X-Apple-I-MD-RINFO=%s", clean)
	}
}

func resolveRinfo(embedded string) string {
	if override := parseRinfoString(os.Getenv("ANISETTE_RINFO")); override != "" {
		return override
	}
	if clean := parseRinfoString(embedded); clean != "" {
		return clean
	}
	rinfoMu.RLock()
	observed := lastKnownRinfo
	rinfoMu.RUnlock()
	if observed != "" {
		return observed
	}
	return defaultRinfo
}

// wrapAdiPB stores a captured rinfo alongside the raw adi.Idms blob using a
// compact self-describing envelope: "APSM" | version(1) | rinfoLen(u16 BE) | rinfo | raw.
// If rinfo is empty, returns the raw adiPB unchanged for full compatibility.
func wrapAdiPB(adiPB []byte, rinfo string) []byte {
	clean := parseRinfoString(rinfo)
	if clean == "" || len(clean) > 64 {
		return adiPB
	}
	out := make([]byte, 0, len(envelopeMagic)+1+2+len(clean)+len(adiPB))
	out = append(out, envelopeMagic...)
	out = append(out, envelopeVersion)
	var lenBuf [2]byte
	binary.BigEndian.PutUint16(lenBuf[:], uint16(len(clean)))
	out = append(out, lenBuf[:]...)
	out = append(out, clean...)
	out = append(out, adiPB...)
	return out
}

// unwrapAdiPB extracts an embedded rinfo (if present) and the underlying adi.Idms bytes.
// Raw un-enveloped adi.Idms blobs are returned as-is with embeddedRinfo == "".
func unwrapAdiPB(raw []byte) (embeddedRinfo string, adiPB []byte) {
	const headerLen = len(envelopeMagic) + 1 + 2
	if len(raw) > headerLen && string(raw[:len(envelopeMagic)]) == envelopeMagic && raw[len(envelopeMagic)] == envelopeVersion {
		rLen := int(binary.BigEndian.Uint16(raw[len(envelopeMagic)+1 : headerLen]))
		if rLen > 0 && headerLen+rLen < len(raw) {
			candidate := parseRinfoString(string(raw[headerLen : headerLen+rLen]))
			if candidate != "" {
				return candidate, raw[headerLen+rLen:]
			}
		}
	}
	return "", raw
}

func gsaClientFor(devID string) *http.Client {
	if devID == "" {
		return httpx.NewClient(nil)
	}
	now := time.Now()
	gsaMu.Lock()
	defer gsaMu.Unlock()
	for id, entry := range gsaClients {
		if now.Sub(entry.lastUsed) > clientTTL {
			entry.client.CloseIdleConnections()
			delete(gsaClients, id)
		}
	}
	if entry, ok := gsaClients[devID]; ok {
		entry.lastUsed = now
		return entry.client
	}
	c := httpx.NewClient(nil)
	gsaClients[devID] = &cachedClient{client: c, lastUsed: now}
	return c
}

func closeAllGSAClients() {
	gsaMu.Lock()
	defer gsaMu.Unlock()
	for id, entry := range gsaClients {
		entry.client.CloseIdleConnections()
		delete(gsaClients, id)
	}
}

func envOr(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
}

func handleClientInfo(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"message": "method not allowed"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{
		"client_info": envOr("ANISETTE_CLIENT_INFO", defaultClientInfo),
		"user_agent":  envOr("ANISETTE_USER_AGENT", defaultUserAgent),
	})
}

func handleGetHeaders(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"result": "GetHeadersError", "message": "method not allowed"})
		return
	}
	var req struct {
		Identifier string `json:"identifier"`
		AdiPB      string `json:"adi_pb"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 64<<10)).Decode(&req); err != nil {
		writeJSON(w, http.StatusOK, map[string]string{"result": "GetHeadersError", "message": "invalid json: " + err.Error()})
		return
	}
	raw, err := base64.StdEncoding.DecodeString(req.AdiPB)
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]string{"result": "GetHeadersError", "message": "invalid adi_pb base64: " + err.Error()})
		return
	}
	embeddedRinfo, innerAdiPB := unwrapAdiPB(raw)
	idms, err := adi.ParseIdms(innerAdiPB)
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]string{"result": "GetHeadersError", "message": "not provisioned for this server (-45061): " + err.Error()})
		return
	}
	mid, otp, err := idms.Headers(time.Now().UTC())
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]string{"result": "GetHeadersError", "message": "otp generation failed: " + err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{
		"result":             "Headers",
		"X-Apple-I-MD-M":     base64.StdEncoding.EncodeToString(mid),
		"X-Apple-I-MD":       base64.StdEncoding.EncodeToString(otp),
		"X-Apple-I-MD-RINFO": resolveRinfo(embeddedRinfo),
	})
}

const wsTimeout = 60 * time.Second

func sendWS(ws *websocket.Conn, v any) error {
	if err := ws.SetDeadline(time.Now().Add(wsTimeout)); err != nil {
		return err
	}
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return websocket.Message.Send(ws, string(b))
}

func recvWS(ws *websocket.Conn, dst any) error {
	if err := ws.SetDeadline(time.Now().Add(wsTimeout)); err != nil {
		return err
	}
	var txt string
	if err := websocket.Message.Receive(ws, &txt); err != nil {
		return err
	}
	return json.Unmarshal([]byte(txt), dst)
}

func handleProvisioningWS(ws *websocket.Conn) {
	defer ws.Close()

	if err := sendWS(ws, map[string]string{"result": "GiveIdentifier"}); err != nil {
		return
	}
	var idMsg struct {
		Identifier string `json:"identifier"`
	}
	if err := recvWS(ws, &idMsg); err != nil {
		return
	}
	idBytes, err := base64.StdEncoding.DecodeString(idMsg.Identifier)
	if err != nil || len(idBytes) != 16 {
		_ = sendWS(ws, map[string]string{"result": "InvalidIdentifier"})
		return
	}
	var hostUUID [16]byte
	copy(hostUUID[:], idBytes)

	if err := sendWS(ws, map[string]string{"result": "GiveStartProvisioningData"}); err != nil {
		return
	}
	var spimMsg struct {
		Spim string `json:"spim"`
	}
	if err := recvWS(ws, &spimMsg); err != nil {
		return
	}
	spim, err := base64.StdEncoding.DecodeString(spimMsg.Spim)
	if err != nil || len(spim) == 0 {
		_ = sendWS(ws, map[string]string{"result": "StartProvisioningError", "message": "invalid spim"})
		return
	}

	pending, err := adi.BeginIdms(hostUUID, spim, time.Now().UTC())
	if err != nil {
		log.Printf("adi.BeginIdms failed: %v", err)
		_ = sendWS(ws, map[string]string{"result": "StartProvisioningError", "message": err.Error()})
		return
	}
	defer pending.Abort()
	cpim := pending.ClientData()

	if err := sendWS(ws, map[string]string{
		"result": "GiveEndProvisioningData",
		"cpim":   base64.StdEncoding.EncodeToString(cpim),
	}); err != nil {
		return
	}
	var endMsg struct {
		Ptm   string          `json:"ptm"`
		Tk    string          `json:"tk"`
		Rinfo json.RawMessage `json:"rinfo"`
	}
	if err := recvWS(ws, &endMsg); err != nil {
		return
	}
	ptm, err := base64.StdEncoding.DecodeString(endMsg.Ptm)
	if err != nil {
		_ = sendWS(ws, map[string]string{"result": "EndProvisioningError", "message": "invalid ptm"})
		return
	}
	tk, err := base64.StdEncoding.DecodeString(endMsg.Tk)
	if err != nil {
		_ = sendWS(ws, map[string]string{"result": "EndProvisioningError", "message": "invalid tk"})
		return
	}

	record, err := pending.Finish(ptm, tk)
	if err != nil {
		log.Printf("adi Finish failed: %v", err)
		_ = sendWS(ws, map[string]string{"result": "EndProvisioningError", "message": err.Error()})
		return
	}
	adiPB, err := record.MarshalBinary()
	if err != nil {
		_ = sendWS(ws, map[string]string{"result": "EndProvisioningError", "message": err.Error()})
		return
	}

	capturedRinfo := parseRinfoJSON(endMsg.Rinfo)
	if capturedRinfo != "" {
		recordObservedRinfo(capturedRinfo)
	}
	payload := wrapAdiPB(adiPB, capturedRinfo)

	if err := sendWS(ws, map[string]string{
		"result": "ProvisioningSuccess",
		"adi_pb": base64.StdEncoding.EncodeToString(payload),
	}); err != nil {
		return
	}
	log.Printf("appleseum-adi: provisioned (%d bytes, rinfo=%s)", len(payload), resolveRinfo(capturedRinfo))
}

func readDecodedBody(resp *http.Response) ([]byte, error) {
	var r io.Reader = resp.Body
	switch strings.ToLower(strings.TrimSpace(resp.Header.Get("Content-Encoding"))) {
	case "gzip":
		gr, err := gzip.NewReader(resp.Body)
		if err != nil {
			return nil, err
		}
		defer gr.Close()
		r = gr
	case "br":
		r = brotli.NewReader(resp.Body)
	}
	return io.ReadAll(io.LimitReader(r, 2<<20))
}

func captureRinfoFromGSAResponse(respHeaders http.Header, body []byte) {
	if h := respHeaders.Get("X-Apple-I-MD-RINFO"); h != "" {
		recordObservedRinfo(h)
		return
	}
	var out map[string]any
	if _, err := plist.Unmarshal(body, &out); err != nil {
		return
	}
	if respMap, ok := out["Response"].(map[string]any); ok {
		if v, exists := respMap["X-Apple-I-MD-RINFO"]; exists && v != nil {
			recordObservedRinfo(fmt.Sprint(v))
		}
	}
}

func forwardGSA(ctx context.Context, rawBody []byte, inHeaders http.Header) (int, []byte, error) {
	var env map[string]any
	if _, err := plist.Unmarshal(rawBody, &env); err != nil {
		return 0, nil, fmt.Errorf("decode plist: %w", err)
	}
	reqMap, _ := env["Request"].(map[string]any)
	cpd, _ := reqMap["cpd"].(map[string]any)
	op, _ := reqMap["o"].(string)

	headers := http.Header{}
	for _, key := range []string{"X-Apple-I-MD", "X-Apple-I-MD-M", "X-Apple-I-MD-LU", "X-Apple-I-MD-RINFO", "X-Mme-Device-Id"} {
		if v, ok := cpd[key].(string); ok && v != "" {
			headers.Set(key, v)
		}
	}
	clientInfo := inHeaders.Get("X-Mme-Client-Info")
	if clientInfo == "" {
		clientInfo = inHeaders.Get("X-MMe-Client-Info")
	}
	if clientInfo == "" {
		clientInfo = envOr("ANISETTE_CLIENT_INFO", defaultClientInfo)
	}
	ua := inHeaders.Get("User-Agent")
	if ua == "" {
		ua = envOr("ANISETTE_USER_AGENT", defaultUserAgent)
	}

	headers.Set("User-Agent", ua)
	headers.Set("Accept", "*/*")
	if accept := inHeaders.Get("Accept"); accept != "" {
		headers.Set("Accept", accept)
	}
	headers.Set("Accept-Encoding", "gzip, deflate, br")
	headers.Set("Accept-Language", "en-us")
	headers.Set("Content-Type", "text/x-xml-plist")
	headers.Set("Connection", "keep-alive")
	if conn := inHeaders.Get("Connection"); conn != "" {
		headers.Set("Connection", conn)
	}
	headers["X-MMe-Client-Info"] = []string{clientInfo}

	for _, pair := range [][2]string{
		{"X-Apple-Client-App-Name", "Xcode"},
		{"X-Apple-I-Client-Bundle-Id", "com.apple.dt.Xcode"},
		{"X-Apple-App-Info", ""},
		{"X-Xcode-Version", ""},
		{"X-Apple-I-SRL-NO", ""},
	} {
		if v := inHeaders.Get(pair[0]); v != "" {
			headers.Set(pair[0], v)
		} else if pair[1] != "" {
			headers.Set(pair[0], pair[1])
		}
		// Empty values are omitted: an empty header value is not the same as no header.
	}

	if cpd != nil {
		delete(cpd, "X-Apple-I-SRL-NO")
	}
	outBody, err := plist.Marshal(env, plist.XMLFormat)
	if err != nil {
		return 0, nil, err
	}

	reqCtx := httpx.WithProfile(ctx, httpx.AuthKit)
	upReq, err := http.NewRequestWithContext(reqCtx, http.MethodPost, gsaUpstreamURL, bytes.NewReader(outBody))
	if err != nil {
		return 0, nil, err
	}
	upReq.Header = headers

	devID, _ := cpd["X-Mme-Device-Id"].(string)
	client := gsaClientFor(devID)

	resp, err := httpx.NoRedirect(client).Do(upReq)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	body, err := readDecodedBody(resp)
	if err != nil {
		return 0, nil, err
	}
	captureRinfoFromGSAResponse(resp.Header, body)
	log.Printf("appleseum-gsa: op=%s status=%d bytes=%d", op, resp.StatusCode, len(body))
	return resp.StatusCode, body, nil
}

func handleGSARelay(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	raw, err := io.ReadAll(io.LimitReader(r.Body, 2<<20))
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	status, body, err := forwardGSA(r.Context(), raw, r.Header)
	if err != nil {
		log.Printf("appleseum-gsa err: %v", err)
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}
	w.Header().Set("Content-Type", "text/x-xml-plist")
	w.WriteHeader(status)
	_, _ = w.Write(body)
}

func formatUUID(b [16]byte) string {
	return fmt.Sprintf("%08X-%04X-%04X-%04X-%012X", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

func midServicePost(ctx context.Context, client *http.Client, endpoint string, devID, localUser string, params map[string]any, at time.Time) (map[string]any, error) {
	body, err := plist.Marshal(map[string]any{"Header": map[string]any{}, "Request": params}, plist.XMLFormat)
	if err != nil {
		return nil, err
	}
	reqCtx := httpx.WithProfile(ctx, httpx.AuthKit)
	req, err := http.NewRequestWithContext(reqCtx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header = http.Header{
		"User-Agent":              {envOr("ANISETTE_USER_AGENT", defaultUserAgent)},
		"Accept":                  {"*/*"},
		"Accept-Encoding":         {"gzip, deflate, br"},
		"Accept-Language":         {"en-us"},
		"Content-Type":            {"text/x-xml-plist"},
		"X-Mme-Device-Id":         {devID},
		"X-MMe-Client-Info":       {envOr("ANISETTE_CLIENT_INFO", defaultClientInfo)},
		"X-Apple-I-MD-LU":         {localUser},
		"X-Apple-Client-App-Name": {"Setup"},
		"X-Apple-I-Client-Time":   {at.UTC().Format(time.RFC3339)},
	}
	resp, err := httpx.NoRedirect(client).Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	raw, err := readDecodedBody(resp)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	var out map[string]any
	if _, err := plist.Unmarshal(raw, &out); err != nil {
		return nil, fmt.Errorf("decode plist: %w", err)
	}
	respMap, _ := out["Response"].(map[string]any)
	if statusMap, ok := respMap["Status"].(map[string]any); ok {
		if ec, exists := statusMap["ec"]; exists && fmt.Sprint(ec) != "0" {
			return nil, fmt.Errorf("Apple rejected request (ec=%v, em=%v)", ec, statusMap["em"])
		}
	}
	if len(respMap) == 0 {
		return nil, fmt.Errorf("missing Response dictionary")
	}
	return respMap, nil
}

func runAppleSelfTest(ctx context.Context) selfTestResult {
	start := time.Now()
	var hostUUID [16]byte
	if _, err := rand.Read(hostUUID[:]); err != nil {
		return selfTestResult{Status: "error", Stage: "uuid", Message: err.Error(), ElapsedMs: time.Since(start).Milliseconds()}
	}
	luHash := sha256.Sum256(hostUUID[:])
	localUser := hex.EncodeToString(luHash[:])
	devID := formatUUID(hostUUID)

	client := httpx.NewClient(nil)
	defer client.CloseIdleConnections()

	now := time.Now().UTC()
	startResp, err := midServicePost(ctx, client, midStartProvisionURL, devID, localUser, map[string]any{}, now)
	if err != nil {
		return selfTestResult{Status: "error", Stage: "startMachineProvisioning", Message: err.Error(), ElapsedMs: time.Since(start).Milliseconds()}
	}
	spimB64, _ := startResp["spim"].(string)
	spim, err := base64.StdEncoding.DecodeString(spimB64)
	if err != nil || len(spim) == 0 {
		return selfTestResult{Status: "error", Stage: "startMachineProvisioning", Message: "missing or invalid spim", ElapsedMs: time.Since(start).Milliseconds()}
	}

	pending, err := adi.BeginIdms(hostUUID, spim, time.Now().UTC())
	if err != nil {
		return selfTestResult{Status: "error", Stage: "adi.BeginIdms", Message: err.Error(), ElapsedMs: time.Since(start).Milliseconds()}
	}
	defer pending.Abort()

	cpimB64 := base64.StdEncoding.EncodeToString(pending.ClientData())
	finishResp, err := midServicePost(ctx, client, midFinishProvisionURL, devID, localUser, map[string]any{"cpim": cpimB64}, time.Now().UTC())
	if err != nil {
		return selfTestResult{Status: "error", Stage: "finishMachineProvisioning", Message: err.Error(), ElapsedMs: time.Since(start).Milliseconds()}
	}
	ptmB64, _ := finishResp["ptm"].(string)
	tkB64, _ := finishResp["tk"].(string)
	ptm, err1 := base64.StdEncoding.DecodeString(ptmB64)
	tk, err2 := base64.StdEncoding.DecodeString(tkB64)
	if err1 != nil || err2 != nil || len(ptm) == 0 || len(tk) == 0 {
		return selfTestResult{Status: "error", Stage: "finishMachineProvisioning", Message: "missing or invalid ptm/tk", ElapsedMs: time.Since(start).Milliseconds()}
	}

	record, err := pending.Finish(ptm, tk)
	if err != nil {
		return selfTestResult{Status: "error", Stage: "adi.Finish", Message: err.Error(), ElapsedMs: time.Since(start).Milliseconds()}
	}
	mid, otp, err := record.Headers(time.Now().UTC())
	if err != nil {
		return selfTestResult{Status: "error", Stage: "adi.Headers", Message: err.Error(), ElapsedMs: time.Since(start).Milliseconds()}
	}

	rinfo := ""
	if v, ok := finishResp["X-Apple-I-MD-RINFO"]; ok && v != nil {
		rinfo = parseRinfoString(fmt.Sprint(v))
		if rinfo != "" {
			recordObservedRinfo(rinfo)
		}
	}
	rinfo = resolveRinfo(rinfo)
	elapsed := time.Since(start).Milliseconds()
	log.Printf("appleseum-adi: live Apple self-test ok (rinfo=%s, %dms)", rinfo, elapsed)
	return selfTestResult{
		Status:    "ok",
		Rinfo:     rinfo,
		ElapsedMs: elapsed,
		MidBytes:  len(mid),
		OtpBytes:  len(otp),
	}
}

func handleSelfTest(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"status": "error", "message": "method not allowed"})
		return
	}
	selfTestMu.Lock()
	defer selfTestMu.Unlock()

	if lastSelfTestResult != nil && time.Since(lastSelfTestAt) < selfTestCacheTTL {
		cached := *lastSelfTestResult
		cached.Cached = true
		writeJSON(w, http.StatusOK, cached)
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	defer cancel()
	res := runAppleSelfTest(ctx)
	if res.Status == "ok" {
		copyRes := res
		lastSelfTestResult = &copyRes
		lastSelfTestAt = time.Now()
		writeJSON(w, http.StatusOK, res)
		return
	}
	writeJSON(w, http.StatusBadGateway, res)
}

func handleHealth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"message": "method not allowed"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{
		"status": "ok",
		"engine": "appleseum-adi-v3",
		"rinfo":  resolveRinfo(""),
	})
}

func main() {
	addr := envOr("LISTEN_ADDR", "127.0.0.1:6969")
	mux := http.NewServeMux()
	mux.HandleFunc("/", handleHealth)
	mux.HandleFunc("/health", handleHealth)
	mux.HandleFunc("/v3/client_info", handleClientInfo)
	mux.HandleFunc("/v3/get_headers", handleGetHeaders)
	mux.HandleFunc("/v3/self_test", handleSelfTest)
	mux.Handle("/v3/provisioning_session", websocket.Server{Handler: handleProvisioningWS})
	mux.HandleFunc("/grandslam/GsService2", handleGSARelay)

	srv := &http.Server{
		Addr:              addr,
		Handler:           mux,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	go func() {
		<-ctx.Done()
		shutCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutCtx)
		closeAllGSAClients()
	}()

	log.Printf("appleseum-adi listening on %s", addr)
	if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatal(err)
	}
}
