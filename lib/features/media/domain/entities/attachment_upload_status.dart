enum AttachmentUploadStatus {
  pending('Pending'),
  compressing('Compressing'),
  uploading('Uploading'),
  uploaded('Uploaded'),
  failed('Failed'),
  cancelled('Cancelled');

  final String value;
  const AttachmentUploadStatus(this.value);

  static AttachmentUploadStatus fromString(String val) {
    final normalized = val.trim().toLowerCase();
    return AttachmentUploadStatus.values.firstWhere(
      (e) =>
          e.value.toLowerCase() == normalized ||
          e.name.toLowerCase() == normalized,
      orElse: () => AttachmentUploadStatus.pending,
    );
  }

  /// Returns the lowercase JSON enum value expected by `Attachment.fromJson`.
  static String normalizeForJson(String? val) {
    if (val == null || val.trim().isEmpty) {
      return AttachmentUploadStatus.pending.name;
    }
    return fromString(val).name;
  }
}
