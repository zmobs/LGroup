import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

IconData attachmentIconFor(String name) {
  final extension = p.extension(name).toLowerCase();
  if (const {
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.bmp',
  }.contains(extension)) {
    return Icons.image_outlined;
  }
  if (extension == '.pdf') {
    return Icons.picture_as_pdf_outlined;
  }
  if (const {'.mp4', '.mov', '.avi', '.mkv', '.webm'}.contains(extension)) {
    return Icons.movie_outlined;
  }
  if (const {'.mp3', '.wav', '.flac', '.aac', '.m4a'}.contains(extension)) {
    return Icons.audiotrack_outlined;
  }
  if (const {'.zip', '.rar', '.7z', '.tar', '.gz'}.contains(extension)) {
    return Icons.folder_zip_outlined;
  }
  if (const {
    '.doc',
    '.docx',
    '.txt',
    '.md',
    '.xls',
    '.xlsx',
    '.ppt',
    '.pptx',
  }.contains(extension)) {
    return Icons.description_outlined;
  }
  return Icons.insert_drive_file_outlined;
}
