// dart format width=100

// ══════════════════════════════════════════════════════════════════════════════
// DdtUploadState — persisted as a string in PendingDdtUploads.state.
//
//   pendingSync ──(online sweep)──► submitting ──(200/201)──► submitted
//   submitting  ──(transport/5xx/426)──► pendingSync
//   submitting  ──(permanent 4xx)──► failed
//
// Every attempt carries the row's own id as the multipart `clientId`, so a retry of the same
// content is deduplicated server-side (200 instead of a second document). That is why transient
// failures — and a process kill mid-upload — safely go back to `pendingSync`; only a permanent
// 4xx (including 409: same clientId, different content) is surfaced as `failed`.
// ══════════════════════════════════════════════════════════════════════════════

enum DdtUploadState {
  pendingSync,
  submitting,
  submitted,
  failed;

  static DdtUploadState fromString(String? s) {
    switch (s) {
      case 'submitting':
        return submitting;
      case 'submitted':
        return submitted;
      case 'failed':
        return failed;
      default:
        return pendingSync;
    }
  }

  String toPersistedString() => name;
}
