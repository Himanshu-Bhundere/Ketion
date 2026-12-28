class DriveConstants {
  /// Single OAuth scope shared across Windows, Android, and iOS.
  /// All platform OAuth clients must belong to the same Google Cloud Project
  /// so every device can read and write the shared Ketion Drive workspace.
  static const List<String> oauthScopes = [
    'https://www.googleapis.com/auth/drive.file',
  ];

  static const String rootFolder = 'Ketion';
  static const String databaseFolder = 'Database';
  static const String attachmentsFolder = 'Attachments';
  static const String backupsFolder = 'Backups';
  static const String configFolder = 'Config';
  static const String logsFolder = 'Logs';

  // Subfolders for Attachments
  static const String imagesFolder = 'images';
  static const String videosFolder = 'videos';
  static const String audioFolder = 'audio';
  static const String filesFolder = 'files';

  // Specific Files
  static const String metadataFileName = 'metadata.json';
  static const String syncDatabaseFileName = 'sync.db';
}
