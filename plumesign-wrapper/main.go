package main

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"fmt"
	"io"
	"math/big"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const defaultMaxRetries = 12

const (
	backoffStart = 300 * time.Millisecond
	backoffMax   = 2 * time.Second
)

func resolveRealBin() string {
	if v := os.Getenv("PLUMESIGN_REAL_BIN"); v != "" {
		return v
	}
	name := "plumesign.real"
	if runtime.GOOS == "windows" {
		name = "plumesign.real.exe"
	}
	if exe, err := os.Executable(); err == nil {
		if resolved, err := filepath.EvalSymlinks(exe); err == nil {
			exe = resolved
		}
		candidate := filepath.Join(filepath.Dir(exe), name)
		if _, err := os.Stat(candidate); err == nil {
			return candidate
		}
	}
	return "/usr/bin/" + name
}

func resolveLogPath() string {
	if v := os.Getenv("PLUMESIGN_WRAPPER_LOG"); v != "" {
		return v
	}
	if info, err := os.Stat("/data"); err == nil && info.IsDir() {
		return "/data/appleseum-adi.log"
	}
	return filepath.Join(os.TempDir(), "appleseum-adi.log")
}

func maxRetries() int {
	if v := os.Getenv("PLUMESIGN_MAX_RETRIES"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 && n <= 64 {
			return n
		}
	}
	return defaultMaxRetries
}

func jitter(min, max time.Duration) time.Duration {
	if max <= min {
		return min
	}
	n, err := rand.Int(rand.Reader, big.NewInt(int64(max-min)+1))
	if err != nil {
		return min
	}
	return min + time.Duration(n.Int64())
}

// retryDelay returns a progressive backoff: 300ms, 600ms, 1200ms, then 2s.
// A small jitter avoids parallel logins hitting Apple in lockstep.
func retryDelay(attempt int) time.Duration {
	shift := attempt - 1
	if shift < 0 {
		shift = 0
	}
	if shift > 3 {
		shift = 3
	}
	d := backoffStart << shift
	if d > backoffMax {
		d = backoffMax
	}
	return d + jitter(0, d/5)
}

// isFatalAuthError reports errors that retrying cannot fix. Stop at once so
// Apple does not cool down the IP or lock the account.
func isFatalAuthError(s string) bool {
	low := strings.ToLower(s)
	for _, marker := range []string{
		"-20209", "account locked", "account is locked", "locked out",
		"-22421", "rate limit", "rate-limit", "ratelimit",
		"too many requests", "http 429", "429 too many", "cooldown",
	} {
		if strings.Contains(low, marker) {
			return true
		}
	}
	return false
}

func logRetry(format string, args ...any) {
	f, err := os.OpenFile(resolveLogPath(), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0644)
	if err != nil {
		return
	}
	defer f.Close()
	_, _ = fmt.Fprintf(f, "%s plumesign-wrapper: "+format+"\n", append([]any{time.Now().UTC().Format("2006/01/02 15:04:05")}, args...)...)
}

func findArg(args []string, flags ...string) string {
	for i := 0; i < len(args); i++ {
		for _, f := range flags {
			if args[i] == f && i+1 < len(args) {
				return args[i+1]
			}
			if strings.HasPrefix(args[i], f+"=") {
				return strings.TrimPrefix(args[i], f+"=")
			}
		}
	}
	return ""
}

func isAccountLogin(args []string) bool {
	return len(args) >= 3 && args[1] == "account" && args[2] == "login"
}

// loginEnv makes the patched plumesign.real do one login attempt per wrapper
// attempt. The wrapper owns the retry loop here, so the inner and outer retry
// loops do not multiply into a long burst of logins.
func loginEnv(base []string) []string {
	out := make([]string, 0, len(base)+1)
	for _, kv := range base {
		if strings.HasPrefix(kv, "PLUMESIGN_LOGIN_ATTEMPTS=") {
			continue
		}
		out = append(out, kv)
	}
	return append(out, "PLUMESIGN_LOGIN_ATTEMPTS=1")
}

func passthrough(realBin string, args []string) {
	cmd := exec.Command(realBin, args...)
	cmd.Stdin = os.Stdin
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	cmd.Env = os.Environ()
	if err := cmd.Run(); err != nil {
		if exitErr, ok := err.(*exec.ExitError); ok {
			os.Exit(exitErr.ExitCode())
		}
		fmt.Fprintf(os.Stderr, "exec %s: %v\n", realBin, err)
		os.Exit(1)
	}
	os.Exit(0)
}

func main() {
	realBin := resolveRealBin()
	if !isAccountLogin(os.Args) {
		passthrough(realBin, os.Args[1:])
	}

	account := findArg(os.Args[1:], "-u", "--username")
	if account == "" {
		// Without a username the prompt order is user-defined and the wrapper
		// cannot reset per-account anisette state; leave it to the real binary.
		passthrough(realBin, os.Args[1:])
	}
	hasPassFlag := findArg(os.Args[1:], "-p", "--password") != ""

	stdinReader := bufio.NewReader(os.Stdin)
	var passwordLine string
	passwordEOF := false
	if !hasPassFlag {
		line, err := stdinReader.ReadString('\n')
		if err != nil && len(line) == 0 {
			passthrough(realBin, os.Args[1:])
		}
		if err != nil {
			passwordEOF = true
		}
		passwordLine = line
		// A password sent without a trailing newline would make the child wait.
		if !strings.HasSuffix(passwordLine, "\n") {
			passwordLine += "\n"
		}
	}

	var activeMu sync.Mutex
	var activeStdin io.WriteCloser
	var activeProc *os.Process
	cancelled := false
	cancelCode := 130
	stdinEOF := passwordEOF
	interactiveCh := make(chan struct{}, 1)

	sigCh := make(chan os.Signal, 2)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	go func() {
		for sig := range sigCh {
			activeMu.Lock()
			already := cancelled
			cancelled = true
			if sig == syscall.SIGTERM {
				cancelCode = 143
			}
			p := activeProc
			activeMu.Unlock()
			if p != nil {
				// A second signal forces the child down.
				if runtime.GOOS == "windows" || already {
					_ = p.Kill()
				} else {
					_ = p.Signal(sig)
				}
			}
		}
	}()

	// Only forward subsequent stdin (2FA codes / SMS selection) once an interactive
	// prompt actually appears, so retries never consume or drop queued stdin input.
	go func() {
		<-interactiveCh
		buf := make([]byte, 1024)
		for {
			n, err := stdinReader.Read(buf)
			if n > 0 {
				activeMu.Lock()
				w := activeStdin
				activeMu.Unlock()
				if w != nil {
					_, _ = w.Write(buf[:n])
				}
			}
			if err != nil {
				activeMu.Lock()
				stdinEOF = true
				w := activeStdin
				activeMu.Unlock()
				if w != nil {
					_ = w.Close()
				}
				return
			}
		}
	}()

	limit := maxRetries()
	for attempt := 1; attempt <= limit; attempt++ {
		activeMu.Lock()
		if cancelled {
			code := cancelCode
			activeMu.Unlock()
			os.Exit(code)
		}
		activeMu.Unlock()

		cmd := exec.Command(realBin, os.Args[1:]...)
		cmd.Env = loginEnv(os.Environ())

		childIn, err := cmd.StdinPipe()
		if err != nil {
			fmt.Fprintf(os.Stderr, "stdin pipe: %v\n", err)
			os.Exit(1)
		}
		outPipe, err := cmd.StdoutPipe()
		if err != nil {
			fmt.Fprintf(os.Stderr, "stdout pipe: %v\n", err)
			os.Exit(1)
		}
		errPipe, err := cmd.StderrPipe()
		if err != nil {
			fmt.Fprintf(os.Stderr, "stderr pipe: %v\n", err)
			os.Exit(1)
		}

		if err := cmd.Start(); err != nil {
			fmt.Fprintf(os.Stderr, "start %s: %v\n", realBin, err)
			os.Exit(1)
		}

		if !hasPassFlag && passwordLine != "" {
			_, _ = io.WriteString(childIn, passwordLine)
		}
		activeMu.Lock()
		activeStdin = childIn
		activeProc = cmd.Process
		eof := stdinEOF
		activeMu.Unlock()
		if eof {
			// Parent stdin already ended: tell later children too.
			_ = childIn.Close()
		}

		var bufMu sync.Mutex
		var outBuf, errBuf bytes.Buffer
		streaming := false

		flushAndStream := func(interactive bool) {
			bufMu.Lock()
			if !streaming {
				streaming = true
				if outBuf.Len() > 0 {
					_, _ = os.Stdout.Write(outBuf.Bytes())
					outBuf.Reset()
				}
				if errBuf.Len() > 0 {
					_, _ = os.Stderr.Write(errBuf.Bytes())
					errBuf.Reset()
				}
				if interactive {
					select {
					case interactiveCh <- struct{}{}:
					default:
					}
				}
			}
			bufMu.Unlock()
		}

		looksInteractive := func(chunk string) bool {
			low := strings.ToLower(chunk)
			low = strings.ReplaceAll(low, "enter password:", "")
			return strings.Contains(low, "2fa") ||
				strings.Contains(low, "two-factor") ||
				strings.Contains(low, "verification") ||
				strings.Contains(low, "security code") ||
				strings.Contains(low, "enter code") ||
				strings.Contains(low, "sms") ||
				strings.Contains(low, "trusted") ||
				strings.Contains(low, "select a") ||
				strings.Contains(low, "phone number")
		}

		var wg sync.WaitGroup
		wg.Add(2)
		pump := func(src io.Reader, dst *os.File, store *bytes.Buffer) {
			defer wg.Done()
			b := make([]byte, 4096)
			for {
				n, rerr := src.Read(b)
				if n > 0 {
					chunk := b[:n]
					bufMu.Lock()
					if streaming {
						bufMu.Unlock()
						_, _ = dst.Write(chunk)
					} else {
						store.Write(chunk)
						s := store.String()
						bufMu.Unlock()
						if looksInteractive(s) {
							flushAndStream(true)
						}
					}
				}
				if rerr != nil {
					return
				}
			}
		}
		go pump(outPipe, os.Stdout, &outBuf)
		go pump(errPipe, os.Stderr, &errBuf)

		wg.Wait()
		waitErr := cmd.Wait()

		activeMu.Lock()
		if activeStdin == childIn {
			activeStdin = nil
		}
		if activeProc == cmd.Process {
			activeProc = nil
		}
		wasCancelled := cancelled
		activeMu.Unlock()
		_ = childIn.Close()

		combined := outBuf.String() + "\n" + errBuf.String()
		is29004 := strings.Contains(combined, "-29004")
		isTransient := strings.Contains(combined, "HTTP 503") ||
			strings.Contains(combined, "503 Service Unavailable") ||
			strings.Contains(combined, "HTTP 502") ||
			strings.Contains(combined, "Connection refused") ||
			strings.Contains(combined, "connectex") ||
			strings.Contains(combined, "error sending request") ||
			strings.Contains(combined, "timed out")
		fatal := isFatalAuthError(combined)

		if !wasCancelled && !streaming && waitErr != nil && fatal {
			logRetry("attempt %d/%d hit lock or rate-limit error; not retrying", attempt, limit)
		}

		if !wasCancelled && !streaming && waitErr != nil && !fatal && (is29004 || isTransient) && attempt < limit {
			reason := "-29004"
			if isTransient && !is29004 {
				reason = "transient"
			}
			delay := retryDelay(attempt)
			logRetry("attempt %d/%d hit %s; reprovisioning in %dms", attempt, limit, reason, delay.Milliseconds())
			if is29004 && account != "" {
				rm := exec.Command(realBin, "anisette", "remove", "-u", account)
				rm.Env = os.Environ()
				_ = rm.Run()
			}
			time.Sleep(delay)
			continue
		}

		flushAndStream(false)
		if waitErr != nil {
			if exitErr, ok := waitErr.(*exec.ExitError); ok {
				os.Exit(exitErr.ExitCode())
			}
			os.Exit(1)
		}
		os.Exit(0)
	}
}
