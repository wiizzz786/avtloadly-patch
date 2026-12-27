package main

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/binary"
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
	defaultClientInfo = "<MacBookPro17,1> <Mac OS X;26.2.2;25C56> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
	defaultUserAgent  = "akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0"
	defaultRinfo      = "50660608"
	gsaUpstreamURL    = "https://gsa.apple.com/grandslam/GsService2"
	clientTTL         = 5 * time.Minute
	envelopeMagic     = "APSM"
	envelopeVersion   = 1
)

type cachedClient struct {
	client   *http.Client
	lastUsed time.Time
}

var (
	gsaMu      sync.Mutex
	gsaClients = map[string]*cachedClient{}

	rinfoMu        sync.RWMutex
	lastKnownRinfo string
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
