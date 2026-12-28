package main

import (
	"slices"
	"testing"
	"time"
)

func TestRetryDelayBackoff(t *testing.T) {
	wantMin := []time.Duration{
		300 * time.Millisecond,
		600 * time.Millisecond,
		1200 * time.Millisecond,
		2000 * time.Millisecond,
		2000 * time.Millisecond,
	}
	for i, minD := range wantMin {
		d := retryDelay(i + 1)
		maxD := minD + minD/5
		if d < minD || d > maxD {
			t.Fatalf("attempt %d delay = %v, want in [%v, %v]", i+1, d, minD, maxD)
		}
	}
}

func TestIsFatalAuthError(t *testing.T) {
	fatalCases := []string{
		"Error: Authentication SRP error -20209: This Apple ID has been locked",
		"HTTP 429 Too Many Requests",
		"Rate limit exceeded",
		"Error -22421",
	}
	for _, s := range fatalCases {
		if !isFatalAuthError(s) {
			t.Fatalf("expected fatal for %q", s)
		}
	}
	nonFatal := []string{
		"Error: Authentication SRP error -29004: environment mismatch",
		"HTTP 503 Service Unavailable",
	}
	for _, s := range nonFatal {
		if isFatalAuthError(s) {
			t.Fatalf("expected non-fatal for %q", s)
		}
	}
}

func TestHelpers(t *testing.T) {
	if !isAccountLogin([]string{"plumesign", "account", "login", "-u", "a@b.com"}) {
		t.Fatal("expected isAccountLogin true")
	}
	if isAccountLogin([]string{"plumesign", "anisette", "list"}) {
		t.Fatal("expected isAccountLogin false")
	}
	if got := findArg([]string{"account", "login", "-u", "a@b.com"}, "-u", "--username"); got != "a@b.com" {
		t.Fatalf("findArg flag = %q", got)
	}
	if got := findArg([]string{"account", "login", "--username=a@b.com"}, "-u", "--username"); got != "a@b.com" {
		t.Fatalf("findArg equals = %q", got)
	}
	env := loginEnv([]string{"FOO=bar", "PLUMESIGN_LOGIN_ATTEMPTS=24"})
	if !slices.Contains(env, "PLUMESIGN_LOGIN_ATTEMPTS=1") || slices.Contains(env, "PLUMESIGN_LOGIN_ATTEMPTS=24") {
		t.Fatalf("unexpected loginEnv: %v", env)
	}
}
