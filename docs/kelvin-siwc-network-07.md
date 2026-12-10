# Kelvin SIWC network 07

Observed iPhone diagnostic: MODEL_RESPONSE · URLSession -1003 · CT=unknown · BYTES=0. The previous verification uses a real successful inference; the current failure occurs before an HTTP response. The official api.openai.com/v1/responses endpoint and OAuth credentials remain unchanged.

One bounded retry is allowed only for a host/DNS resolution error with no HTTP response or received bytes. No retry on HTTP errors, timeouts or partial streams. Same request ID, no external DNS, proxy, or credential forwarding. Persistent DNS failure restores the unsent draft and presents localized guidance and a network warning instead of a green check.

Portable checks: 153 contract scenarios and 11 local HTTP transport scenarios. Swift syntax checked. Not a full iOS Xcode build; not tested on the affected iPhone or network. Persistent device/network DNS problems cannot be repaired by the application alone. Try opening https://api.openai.com/v1/models in Safari without credentials, and switch networks if it cannot resolve. An HTTP authentication error proves the host is reachable, not successful authorization.
