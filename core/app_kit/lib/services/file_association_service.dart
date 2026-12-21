import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import 'project_file_service.dart';

/// 文件关联操作的结果。
class FileAssociationResult {
  const FileAssociationResult({required this.success, required this.message});

  final bool success;
  final String message;
}

class FileAssociationException implements Exception {
  const FileAssociationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Windows 文件关联：让资源管理器右键「打开方式」里出现 DoBuilder。
///
/// 不改变任何文件类型的系统默认打开方式：双击 `.bat` 仍然执行脚本，
/// 双击其他文本文件仍走系统默认程序，DoBuilder 只出现在「打开方式」里。
///
/// 注册项全部写在 `HKEY_CURRENT_USER` 下，只影响当前用户，不需要管理员权限：
///
/// - `Software\Classes\DoBuilder.TextEditor`：标准 ProgID，带图标与
///   `shell\open\command`，「打开方式」里以此显示名称与图标；
/// - `Software\Classes\Applications\<exe>` + `SupportedTypes`：让程序出现在
///   「打开方式 → 选择其他应用」列表里；
/// - `...\Explorer\FileExts\<ext>\OpenWithList`：Windows 标准 MRU 推荐机制，
///   让程序出现在右键「打开方式」的推荐列表里。
///
/// 注意两条 Windows 行为（旧版本都踩过，`register`/`unregister` 会清理残留）：
/// - 不能在扩展名键（如 `.bat\shell`）下注册自定义动词，它会覆盖 ProgID 的
///   默认动作，导致双击 `.bat` 不再执行脚本；
/// - 不能在 `HKCU\Software\Classes\<ext>\OpenWithProgids` 里引用第三方
///   ProgID，Windows 会拒绝回退到默认 ProgID，双击时弹出「打开方式」选择框。
class FileAssociationService {
  FileAssociationService({String? executablePath})
    : _executablePath = executablePath ?? Platform.resolvedExecutable;

  /// 注册时使用的 ProgID。
  static const String progId = 'DoBuilder.TextEditor';

  /// 「打开方式」列表里显示的名称。
  static const String displayName = 'DoBuilder 文本编辑器';

  /// 参与文件关联的文本扩展名。
  ///
  /// 与 [ProjectFileService] 的白名单共用一份数据：新增可编辑文本类型只改
  /// 那里，资源管理器「打开方式」自动跟上，避免两份列表漂移（`.pem` 就曾
  /// 因为漏加而只能从应用内打开）。
  static List<String> get textExtensions =>
      ProjectFileService.supportedTextExtensions.toList()..sort();

  static const String _classesRoot = r'Software\Classes';
  static const String _fileExts =
      r'Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts';
  static const int _errorSuccess = 0;
  static const int _errorFileNotFound = 2;
  static const int _errorNoMoreItems = 259;

  final String _executablePath;

  /// 当前进程的可执行文件路径。
  String get executablePath => _executablePath;

  /// 只有 Windows 支持文件关联。
  bool get isSupported => Platform.isWindows;

  /// 是否已经注册过。
  bool isRegistered() {
    if (!isSupported) {
      return false;
    }
    return _keyExists('$_classesRoot\\$progId');
  }

  /// 注册文件关联。
  FileAssociationResult register() {
    if (!isSupported) {
      return const FileAssociationResult(
        success: false,
        message: '当前系统不支持文件关联',
      );
    }
    if (_executablePath.trim().isEmpty) {
      return const FileAssociationResult(
        success: false,
        message: '找不到程序路径，无法注册',
      );
    }

    final command = '"$_executablePath" "%1"';
    final executableName = p.basename(_executablePath);
    final extensions = textExtensions;

    try {
      // 标准 ProgID：图标、友好名称与打开命令。
      _writeKey('$_classesRoot\\$progId', defaultValue: displayName);
      _writeKey(
        '$_classesRoot\\$progId\\FriendlyTypeName',
        defaultValue: displayName,
      );
      _writeKey(
        '$_classesRoot\\$progId\\DefaultIcon',
        defaultValue: '$_executablePath,0',
      );
      _writeKey(
        '$_classesRoot\\$progId\\shell\\open\\command',
        defaultValue: command,
      );

      // 让程序出现在「打开方式 → 选择其他应用」的列表里。
      _writeKey(
        '$_classesRoot\\Applications\\$executableName',
        defaultValue: displayName,
      );
      _writeKey(
        '$_classesRoot\\Applications\\$executableName\\SupportedTypes',
        multiString: extensions,
      );
      _writeKey(
        '$_classesRoot\\Applications\\$executableName\\shell\\open\\command',
        defaultValue: command,
      );

      for (final extension in extensions) {
        // 清理旧版本写入 `Software\Classes\<ext>` 的注册项，它们会破坏系统
        // 默认打开方式（见类注释）。其他软件写入的值不能动。
        _deleteTree('$_classesRoot\\$extension\\shell\\DoBuilderOpen');
        _deleteValue('$_classesRoot\\$extension\\OpenWithProgids', progId);
        _deleteKeyIfEmpty('$_classesRoot\\$extension\\OpenWithProgids');
        _deleteKeyIfEmpty('$_classesRoot\\$extension');
        // 「打开方式」推荐列表走 FileExts\OpenWithList，不碰 Classes\<ext>。
        _registerInOpenWithList(extension, executableName);
      }
    } on FileAssociationException catch (error) {
      return FileAssociationResult(success: false, message: error.message);
    } catch (error) {
      return FileAssociationResult(success: false, message: '注册失败：$error');
    }

    return FileAssociationResult(
      success: true,
      message: '已注册，资源管理器右键「打开方式」里可以选择 DoBuilder',
    );
  }

  /// 取消文件关联。
  FileAssociationResult unregister() {
    if (!isSupported) {
      return const FileAssociationResult(
        success: false,
        message: '当前系统不支持文件关联',
      );
    }

    final executableName = p.basename(_executablePath);
    final extensions = textExtensions;
    try {
      _deleteTree('$_classesRoot\\$progId');
      _deleteTree('$_classesRoot\\Applications\\$executableName');
      for (final extension in extensions) {
        _deleteValue('$_classesRoot\\$extension\\OpenWithProgids', progId);
        _deleteTree('$_classesRoot\\$extension\\shell\\DoBuilderOpen');
        _deleteKeyIfEmpty('$_classesRoot\\$extension\\OpenWithProgids');
        _deleteKeyIfEmpty('$_classesRoot\\$extension');
        _unregisterFromOpenWithList(extension, executableName);
      }
    } on FileAssociationException catch (error) {
      return FileAssociationResult(success: false, message: error.message);
    } catch (error) {
      return FileAssociationResult(success: false, message: '取消失败：$error');
    }

    return const FileAssociationResult(success: true, message: '已取消文件关联');
  }

  bool _keyExists(String path) {
    final name = path.toNativeUtf16();
    try {
      final handle = calloc<IntPtr>();
      try {
        final status = RegOpenKeyEx(
          HKEY_CURRENT_USER,
          name,
          0,
          KEY_READ,
          handle,
        );
        if (status != _errorSuccess) {
          return false;
        }
        RegCloseKey(handle.value);
        return true;
      } finally {
        calloc.free(handle);
      }
    } finally {
      malloc.free(name);
    }
  }

  /// 打开（不存在则创建）一个可读写键，返回句柄。
  int _openOrCreate(String path, {bool writable = true}) {
    final access = writable ? KEY_READ | KEY_WRITE : KEY_READ;
    final name = path.toNativeUtf16();
    final handle = calloc<IntPtr>();
    try {
      var status = RegOpenKeyEx(HKEY_CURRENT_USER, name, 0, access, handle);
      if (status == _errorSuccess) {
        return handle.value;
      }
      if (!writable) {
        throw FileAssociationException('无法读取注册表项 $path（错误码 $status）');
      }
      status = RegCreateKeyEx(
        HKEY_CURRENT_USER,
        name,
        0,
        nullptr,
        0,
        access,
        nullptr,
        handle,
        nullptr,
      );
      if (status != _errorSuccess) {
        throw FileAssociationException('无法写入注册表项 $path（错误码 $status）');
      }
      return handle.value;
    } finally {
      calloc.free(handle);
      malloc.free(name);
    }
  }

  void _writeKey(
    String path, {
    String? defaultValue,
    List<String>? multiString,
    Map<String, String>? values,
  }) {
    final handle = _openOrCreate(path);
    try {
      if (defaultValue != null) {
        _setString(handle, null, defaultValue);
      }
      if (multiString != null) {
        _setMultiString(handle, null, multiString);
      }
      if (values != null) {
        for (final entry in values.entries) {
          _setString(handle, entry.key, entry.value);
        }
      }
    } finally {
      RegCloseKey(handle);
    }
  }

  void _setString(int hKey, String? valueName, String value) {
    _setBytes(hKey, valueName, REG_SZ, _encodeString(value));
  }

  void _setMultiString(int hKey, String? valueName, List<String> values) {
    _setBytes(hKey, valueName, REG_MULTI_SZ, _encodeMultiString(values));
  }

  void _setBytes(int hKey, String? valueName, int type, Uint8List bytes) {
    final name = valueName?.toNativeUtf16();
    final data = calloc<Uint8>(bytes.length);
    try {
      data.asTypedList(bytes.length).setAll(0, bytes);
      final status = RegSetValueEx(
        hKey,
        name ?? nullptr,
        0,
        type,
        data,
        bytes.length,
      );
      if (status != _errorSuccess) {
        throw FileAssociationException('写入注册表值失败（错误码 $status）');
      }
    } finally {
      calloc.free(data);
      if (name != null) {
        malloc.free(name);
      }
    }
  }

  void _deleteTree(String path) {
    final name = path.toNativeUtf16();
    try {
      RegDeleteTree(HKEY_CURRENT_USER, name);
    } finally {
      malloc.free(name);
    }
  }

  void _deleteValue(String path, String valueName) {
    final keyName = path.toNativeUtf16();
    final value = valueName.toNativeUtf16();
    try {
      final handle = calloc<IntPtr>();
      try {
        final status = RegOpenKeyEx(
          HKEY_CURRENT_USER,
          keyName,
          0,
          KEY_SET_VALUE,
          handle,
        );
        if (status != _errorSuccess) {
          return;
        }
        RegDeleteValue(handle.value, value);
        RegCloseKey(handle.value);
      } finally {
        calloc.free(handle);
      }
    } finally {
      malloc.free(keyName);
      malloc.free(value);
    }
  }

  /// 键里没有子键、命名值和默认值时删除它，恢复系统默认状态。
  void _deleteKeyIfEmpty(String path) {
    final name = path.toNativeUtf16();
    final handle = calloc<IntPtr>();
    final subKeys = calloc<Uint32>();
    final maxSubKeyLen = calloc<Uint32>();
    final maxClassLen = calloc<Uint32>();
    final values = calloc<Uint32>();
    final maxValueNameLen = calloc<Uint32>();
    final maxValueLen = calloc<Uint32>();
    final securityDescriptor = calloc<Uint32>();
    final lastWrite = calloc<FILETIME>();
    try {
      final status = RegOpenKeyEx(HKEY_CURRENT_USER, name, 0, KEY_READ, handle);
      if (status != _errorSuccess) {
        return;
      }
      try {
        final info = RegQueryInfoKey(
          handle.value,
          nullptr,
          nullptr,
          nullptr,
          subKeys,
          maxSubKeyLen,
          maxClassLen,
          values,
          maxValueNameLen,
          maxValueLen,
          securityDescriptor,
          lastWrite,
        );
        if (info != _errorSuccess) {
          return;
        }
        if (subKeys.value != 0 || values.value != 0) {
          return;
        }
        if (_hasDefaultValue(handle.value)) {
          return;
        }
        RegDeleteKey(HKEY_CURRENT_USER, name);
      } finally {
        RegCloseKey(handle.value);
      }
    } finally {
      calloc.free(handle);
      calloc.free(subKeys);
      calloc.free(maxSubKeyLen);
      calloc.free(maxClassLen);
      calloc.free(values);
      calloc.free(maxValueNameLen);
      calloc.free(maxValueLen);
      calloc.free(securityDescriptor);
      calloc.free(lastWrite);
      malloc.free(name);
    }
  }

  bool _hasDefaultValue(int hKey) {
    final type = calloc<Uint32>();
    final size = calloc<Uint32>()..value = 0;
    try {
      final status = RegQueryValueEx(
        hKey,
        nullptr,
        nullptr,
        type,
        nullptr,
        size,
      );
      return status != _errorFileNotFound;
    } finally {
      calloc.free(type);
      calloc.free(size);
    }
  }

  void _registerInOpenWithList(String extension, String executableName) {
    final path = '$_fileExts\\$extension\\OpenWithList';
    final handle = _openOrCreate(path);
    try {
      final values = _readStringValues(handle);
      final mru = values.remove('MRUList') ?? '';
      final wanted = executableName.trim().toLowerCase();
      String? letter;
      for (final entry in values.entries) {
        if (entry.value.trim().toLowerCase() == wanted) {
          letter = entry.key;
          break;
        }
      }
      if (letter == null) {
        for (var index = 0; index < 26; index++) {
          final candidate = String.fromCharCode(97 + index);
          if (!values.containsKey(candidate)) {
            letter = candidate;
            break;
          }
        }
        letter ??= mru.isEmpty ? 'a' : mru[mru.length - 1];
        _setString(handle, letter, executableName);
      }
      final rest = mru
          .split('')
          .where((item) => item != letter && values.containsKey(item))
          .join();
      _setString(handle, 'MRUList', '$letter$rest');
    } finally {
      RegCloseKey(handle);
    }
  }

  void _unregisterFromOpenWithList(String extension, String executableName) {
    final path = '$_fileExts\\$extension\\OpenWithList';
    final name = path.toNativeUtf16();
    final handle = calloc<IntPtr>();
    try {
      final status = RegOpenKeyEx(HKEY_CURRENT_USER, name, 0, KEY_READ, handle);
      if (status != _errorSuccess) {
        return;
      }
      final values = _readStringValues(handle.value);
      final mru = values.remove('MRUList') ?? '';
      final wanted = executableName.trim().toLowerCase();
      final letters = values.entries
          .where((entry) => entry.value.trim().toLowerCase() == wanted)
          .map((entry) => entry.key)
          .toSet();
      RegCloseKey(handle.value);
      if (letters.isEmpty) {
        return;
      }
      for (final letter in letters) {
        _deleteValue(path, letter);
      }
      final rest = mru
          .split('')
          .where((item) => !letters.contains(item))
          .join();
      if (rest.isEmpty) {
        _deleteValue(path, 'MRUList');
      } else {
        _writeKey(path, values: <String, String>{'MRUList': rest});
      }
      _deleteKeyIfEmpty(path);
    } finally {
      calloc.free(handle);
      malloc.free(name);
    }
  }

  Map<String, String> _readStringValues(int hKey) {
    final result = <String, String>{};
    final nameBuffer = calloc<Uint16>(256);
    final nameLength = calloc<Uint32>();
    final type = calloc<Uint32>();
    final dataBuffer = calloc<Uint8>(2048);
    final dataLength = calloc<Uint32>();
    try {
      for (var index = 0; ; index++) {
        nameLength.value = 256;
        dataLength.value = 2048;
        final status = RegEnumValue(
          hKey,
          index,
          nameBuffer.cast<Utf16>(),
          nameLength,
          nullptr,
          type,
          dataBuffer,
          dataLength,
        );
        if (status == _errorNoMoreItems) {
          break;
        }
        if (status != _errorSuccess) {
          continue;
        }
        if (type.value != REG_SZ) {
          continue;
        }
        final name = nameBuffer.cast<Utf16>().toDartString(
          length: nameLength.value,
        );
        final chars = dataLength.value ~/ 2;
        final data = dataBuffer.cast<Uint16>();
        final text = StringBuffer();
        for (var position = 0; position < chars; position++) {
          final unit = data[position];
          if (unit == 0) {
            break;
          }
          text.writeCharCode(unit);
        }
        result[name] = text.toString();
      }
    } finally {
      calloc.free(nameBuffer);
      calloc.free(nameLength);
      calloc.free(type);
      calloc.free(dataBuffer);
      calloc.free(dataLength);
    }
    return result;
  }

  Uint8List _encodeString(String value) {
    final units = value.codeUnits;
    final bytes = Uint8List((units.length + 1) * 2);
    final view = ByteData.sublistView(bytes);
    for (var index = 0; index < units.length; index++) {
      view.setUint16(index * 2, units[index], Endian.little);
    }
    return bytes;
  }

  Uint8List _encodeMultiString(List<String> values) {
    final buffer = StringBuffer();
    for (final value in values) {
      buffer
        ..write(value)
        ..write('\u0000');
    }
    buffer.write('\u0000');
    return _encodeString(buffer.toString());
  }
}
