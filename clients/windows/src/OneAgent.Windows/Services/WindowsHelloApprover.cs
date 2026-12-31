using Windows.Security.Credentials.UI;

namespace OneAgent.Windows.Services;

public enum HelloOutcome
{
    Verified,
    Denied,
    Canceled,
    Unavailable,
    Failed,
}

/// <summary>
/// Windows Hello (UserConsentVerifier) step-up for high-risk approval requests.
/// Must be awaited on the UI thread because UserConsentVerifier shows a system prompt.
/// </summary>
public static class WindowsHelloApprover
{
    public static async Task<HelloOutcome> VerifyAsync(string message)
    {
        try
        {
            var availability = await UserConsentVerifier.CheckAvailabilityAsync();
            if (availability != UserConsentVerifierAvailability.Available)
            {
                return HelloOutcome.Unavailable;
            }
            var result = await UserConsentVerifier.RequestVerificationAsync(message);
            return result switch
            {
                UserConsentVerificationResult.Verified => HelloOutcome.Verified,
                UserConsentVerificationResult.Canceled => HelloOutcome.Canceled,
                UserConsentVerificationResult.DeviceNotPresent => HelloOutcome.Unavailable,
                UserConsentVerificationResult.NotConfiguredForUser => HelloOutcome.Unavailable,
                UserConsentVerificationResult.DisabledByPolicy => HelloOutcome.Unavailable,
                UserConsentVerificationResult.DeviceBusy => HelloOutcome.Failed,
                UserConsentVerificationResult.RetriesExhausted => HelloOutcome.Denied,
                _ => HelloOutcome.Denied,
            };
        }
        catch
        {
            return HelloOutcome.Failed;
        }
    }
}
