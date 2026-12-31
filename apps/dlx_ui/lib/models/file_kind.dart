import 'package:material_ui/material_ui.dart' show IconData, Icons;

/// What a file is, judged by the ending of its name.
enum FileKind {
  video(
    'Videos',
    Icons.movie_outlined,
    'mp4 mkv avi mov webm flv wmv m4v ts m3u8',
  ),
  audio('Music', Icons.music_note_outlined, 'mp3 flac aac wav ogg opus m4a'),
  image('Images', Icons.image_outlined, 'jpg jpeg png gif webp svg avif bmp'),
  archive(
    'Archives',
    Icons.folder_zip_outlined,
    'zip gz tar rar 7z bz2 xz zst',
  ),
  disc('Disc images', Icons.album_outlined, 'iso dmg img'),
  program('Programs', Icons.apps_outlined, 'exe msi deb rpm apk pkg appimage'),
  document(
    'Documents',
    Icons.description_outlined,
    'pdf epub mobi djvu doc docx xls xlsx ppt pptx odt txt md',
  ),
  other('', Icons.insert_drive_file_outlined, '');

  const FileKind(this.folder, this.icon, this._endings);

  /// Name of its folder in English; other kinds have none.
  final String folder;
  final IconData icon;
  final String _endings;

  static FileKind of(String filename) {
    final ending = filename.split('.').last.toLowerCase();
    return values.firstWhere(
      (kind) => kind._endings.split(' ').contains(ending),
      orElse: () => other,
    );
  }
}
