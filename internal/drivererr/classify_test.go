package drivererr

import "testing"

func TestClassifyQuotaAndRateLimit(t *testing.T) {
	cases := []struct {
		text string
		code string
		ok   bool
	}{
		{"You have exceeded your current quota. Please check billing.", CodeQuotaExhausted, true},
		{"Claude AI usage limit reached|1712345678", CodeQuotaExhausted, true},
		{"insufficient_quota: out of extra usage", CodeQuotaExhausted, true},
		{"HTTP 429 Too Many Requests: rate limit exceeded", CodeRateLimited, true},
		{"API Error: 429 rate_limit_error", CodeRateLimited, true},
		{"The model is overloaded, please try again later", CodeRateLimited, true},
		{"model produced an invalid tool call", "", false},
	}
	for _, tc := range cases {
		got, ok := Classify(tc.text)
		if got != tc.code || ok != tc.ok {
			t.Fatalf("Classify(%q) = (%q,%v), want (%q,%v)", tc.text, got, ok, tc.code, tc.ok)
		}
	}
}

func TestSuggestedHandoffDrivers(t *testing.T) {
	got := SuggestedHandoffDrivers("claude")
	if len(got) != 2 || got[0] != "codex" || got[1] != "kimi" {
		t.Fatalf("unexpected suggestions: %v", got)
	}
	data := ErrorData("codex", "quota exceeded")
	if data["error_code"] != CodeQuotaExhausted {
		t.Fatalf("unexpected error data: %v", data)
	}
	drivers, _ := data["suggested_handoff_drivers"].([]string)
	if len(drivers) != 2 || drivers[0] != "claude" || drivers[1] != "kimi" {
		t.Fatalf("unexpected suggested drivers: %v", data["suggested_handoff_drivers"])
	}
}
