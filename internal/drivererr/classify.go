// Package drivererr classifies upstream CLI quota and rate-limit failures and
// suggests alternate drivers for cross-driver handoff.
package drivererr

import "strings"

const (
	CodeQuotaExhausted = "ERR_DRIVER_QUOTA_EXHAUSTED"
	CodeRateLimited    = "ERR_DRIVER_RATE_LIMITED"
)

var orderedDrivers = []string{"claude", "codex", "kimi"}

// SuggestedHandoffDrivers returns the other Tier-1 drivers in stable order.
func SuggestedHandoffDrivers(driverID string) []string {
	driverID = strings.ToLower(strings.TrimSpace(driverID))
	out := make([]string, 0, len(orderedDrivers))
	for _, id := range orderedDrivers {
		if id != driverID {
			out = append(out, id)
		}
	}
	return out
}

var quotaPatterns = []string{
	"insufficient_quota",
	"quota exceeded",
	"quota_exhausted",
	"exceeded your current quota",
	"out of extra usage",
	"usage limit reached",
	"usage limit",
	"credit balance is too low",
	"insufficient credits",
	"plan limit reached",
	"monthly limit reached",
	"billing limit",
	"no remaining quota",
	"配额",
	"额度不足",
	"用量上限",
}

var ratePatterns = []string{
	"rate limit",
	"rate_limit",
	"ratelimit",
	"rate-limit",
	"too many requests",
	"http 429",
	"status 429",
	"error 429",
	"429 too many",
	"overloaded",
	"throttled",
	"try again later",
	"requests per minute",
	"tokens per minute",
	"请求过于频繁",
	"限流",
}

// Classify inspects an upstream error/output message and returns a stable error
// code (ERR_DRIVER_QUOTA_EXHAUSTED or ERR_DRIVER_RATE_LIMITED) when recognized.
func Classify(text string) (string, bool) {
	lower := strings.ToLower(strings.TrimSpace(text))
	if lower == "" {
		return "", false
	}
	for _, pat := range quotaPatterns {
		if strings.Contains(lower, pat) {
			return CodeQuotaExhausted, true
		}
	}
	for _, pat := range ratePatterns {
		if strings.Contains(lower, pat) {
			return CodeRateLimited, true
		}
	}
	return "", false
}

// IsLimitCode reports whether code is a quota/rate-limit handoff error code.
func IsLimitCode(code string) bool {
	return code == CodeQuotaExhausted || code == CodeRateLimited
}

// ErrorData builds the ACP JSON-RPC error data payload for a handoff-eligible failure.
func ErrorData(driverID, text string) map[string]any {
	code := ""
	if classified, ok := Classify(text); ok {
		code = classified
	}
	return map[string]any{
		"error_code":                code,
		"suggested_handoff_drivers": SuggestedHandoffDrivers(driverID),
	}
}
