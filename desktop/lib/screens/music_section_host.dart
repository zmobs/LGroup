import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/core/terminal_platforms.dart';
import 'package:lgroup_app_kit/services/library/library_cover_cache.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_dispatchers.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host_bindings.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_http_client.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_script_page_host.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_tokens.dart';

import 'music_player_page.dart';

/// 音乐分区宿主：已安装并启用 `com.dobuilder.music` 插件时渲染插件页，
/// 否则回落到内置的 [MusicPlayerPage]，保证未装插件时功能不丢。
class MusicSectionHost extends StatefulWidget {
  const MusicSectionHost({
    super.key,
    required this.dataDirectory,
    required this.isActive,
  });

  static const String pluginId = 'com.dobuilder.music';

  final Directory dataDirectory;
  final bool isActive;

  @override
  State<MusicSectionHost> createState() => _MusicSectionHostState();
}

class _MusicSectionHostState extends State<MusicSectionHost> {
  PluginHostEntry? _entry;
  PluginActionDispatcher? _dispatcher;
  String _entrySignature = '';

  @override
  void initState() {
    super.initState();
    PluginCatalogService.instance.addListener(_handleCatalogChanged);
    unawaited(_loadCatalog());
  }

  @override
  void didUpdateWidget(covariant MusicSectionHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dataDirectory.path != widget.dataDirectory.path) {
      _syncEntry(null);
      unawaited(_loadCatalog());
    } else if (widget.isActive && !oldWidget.isActive) {
      unawaited(_loadCatalog());
    }
  }

  Future<void> _loadCatalog() async {
    final catalog = PluginCatalogService.instance;
    await catalog.load(dataDirectory: widget.dataDirectory);
    if (!mounted) {
      return;
    }
    _syncEntry(catalog.entryFor(MusicSectionHost.pluginId));
  }

  void _handleCatalogChanged() {
    if (!mounted) {
      return;
    }
    final catalog = PluginCatalogService.instance;
    if (catalog.entries.isEmpty && !catalog.loaded) {
      return;
    }
    _syncEntry(catalog.entryFor(MusicSectionHost.pluginId));
  }

  void _syncEntry(PluginHostEntry? entry) {
    final usable =
        entry != null &&
        entry.usable &&
        (entry.isScriptUi || entry.document != null);
    final next = usable ? entry : null;
    final signature = next == null
        ? ''
        : '${next.manifest.id}@${next.manifest.version}';
    if (signature == _entrySignature && (next == null || _dispatcher != null)) {
      return;
    }
    _disposeDispatcher();
    final dispatcher = next == null
        ? null
        : pluginDispatcherForEntry(
            entry: next,
            dataDirectory: widget.dataDirectory,
            httpFetcher: fetchPluginHttp,
            httpPostFetcher: fetchPluginHttpPost,
            notifier: notifyPluginHost,
          );
    if (!mounted) {
      if (dispatcher is DisposablePluginActionDispatcher) {
        dispatcher.dispose();
      }
      return;
    }
    setState(() {
      _entrySignature = signature;
      _entry = next;
      _dispatcher = dispatcher;
    });
  }

  void _disposeDispatcher() {
    final dispatcher = _dispatcher;
    _dispatcher = null;
    if (dispatcher is DisposablePluginActionDispatcher) {
      dispatcher.dispose();
    }
  }

  @override
  void dispose() {
    PluginCatalogService.instance.removeListener(_handleCatalogChanged);
    _disposeDispatcher();
    super.dispose();
  }

  ImageProvider? _resolveImage(String src) {
    final asset = _entry?.assets.imageProvider(src);
    if (asset != null) {
      return asset;
    }
    return LibraryCoverCache.instance.providerFor(widget.dataDirectory, src);
  }

  @override
  Widget build(BuildContext context) {
    final entry = _entry;
    final dispatcher = _dispatcher;
    if (entry != null && dispatcher != null) {
      final env = <String, Object?>{
        'role': currentTerminalRole().name,
        'platform': currentTerminalPlatform()?.id ?? '',
        ...pluginThemeEnv(context),
      };
      if (entry.isScriptUi) {
        final uiEngine = dispatcher is PluginScriptActionDispatcher
            ? dispatcher.uiEngine
            : null;
        if (uiEngine != null) {
          return PluginScriptPageHost(
            key: ValueKey<String>(
              'music-plugin-${entry.manifest.id}-${entry.manifest.version}',
            ),
            pluginId: entry.manifest.id,
            fallbackTitle: entry.manifest.name,
            engine: uiEngine,
            dispatcher: dispatcher,
            imageResolver: _resolveImage,
            env: env,
          );
        }
      }
      final document = entry.document;
      if (document != null) {
        return PluginPageHost(
          key: ValueKey<String>(
            'music-plugin-${entry.manifest.id}-${entry.manifest.version}',
          ),
          pluginId: entry.manifest.id,
          document: document,
          dispatcher: dispatcher,
          imageResolver: _resolveImage,
          env: env,
        );
      }
    }
    return MusicPlayerPage(
      dataDirectory: widget.dataDirectory,
      isActive: widget.isActive,
    );
  }
}
