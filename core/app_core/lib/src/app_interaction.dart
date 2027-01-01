import 'dart:async';

/// 交互卡选项（问题选项或权限按钮）。
class AppInteractionOption {
  const AppInteractionOption({
    required this.id,
    required this.label,
    this.risk = '',
  });

  final String id;
  final String label;
  final String risk;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'label': label,
    if (risk.trim().isNotEmpty) 'risk': risk.trim(),
  };

  static AppInteractionOption? tryParse(Object? value) {
    if (value is String) {
      final text = value.trim();
      return text.isEmpty ? null : AppInteractionOption(id: text, label: text);
    }
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    final label = value['label'];
    final idText = id is String ? id.trim() : '';
    final labelText = label is String ? label.trim() : '';
    if (idText.isEmpty && labelText.isEmpty) {
      return null;
    }
    return AppInteractionOption(
      id: idText.isEmpty ? labelText : idText,
      label: labelText.isEmpty ? idText : labelText,
      risk: value['risk'] is String ? '${value['risk']}'.trim() : '',
    );
  }
}

/// 权限请求的上下文细节（工具名、命令、目标路径、差异摘要）。
class AppInteractionDetails {
  const AppInteractionDetails({
    this.tool = '',
    this.command = '',
    this.paths = const <String>[],
    this.diffSummary = '',
  });

  final String tool;
  final String command;
  final List<String> paths;
  final String diffSummary;

  bool get isEmpty =>
      tool.isEmpty && command.isEmpty && paths.isEmpty && diffSummary.isEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (tool.isNotEmpty) 'tool': tool,
    if (command.isNotEmpty) 'command': command,
    if (paths.isNotEmpty) 'paths': paths,
    if (diffSummary.isNotEmpty) 'diffSummary': diffSummary,
  };

  static AppInteractionDetails? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final pathsRaw = value['paths'];
    final details = AppInteractionDetails(
      tool: value['tool'] is String ? '${value['tool']}'.trim() : '',
      command: value['command'] is String ? '${value['command']}'.trim() : '',
      paths: pathsRaw is List
          ? <String>[
              for (final item in pathsRaw)
                if (item is String && item.trim().isNotEmpty) item.trim(),
            ]
          : const <String>[],
      diffSummary: value['diffSummary'] is String
          ? '${value['diffSummary']}'.trim()
          : '',
    );
    return details.isEmpty ? null : details;
  }
}

/// 一条应用交互（提问 / 权限请求，§3.4）。
class AppInteraction {
  const AppInteraction({
    required this.interactionId,
    required this.kind,
    required this.prompt,
    this.options = const <AppInteractionOption>[],
    this.multiSelect = false,
    this.allowFreeText = false,
    this.details,
    this.status = 'pending',
    this.answer = '',
    this.answeredBy = '',
    this.answeredAt = 0,
    this.expiresAt = 0,
  });

  final String interactionId;

  /// `question` / `permission`。
  final String kind;
  final String prompt;
  final List<AppInteractionOption> options;
  final bool multiSelect;
  final bool allowFreeText;
  final AppInteractionDetails? details;

  /// `pending / answered / rejected / expired / canceled`。
  final String status;
  final String answer;
  final String answeredBy;
  final int answeredAt;
  final int expiresAt;

  bool get isPermission => kind == 'permission';
  bool get isPending => status == 'pending';
  String get waitingPhase =>
      isPermission ? 'waiting_approval' : 'waiting_input';

  AppInteraction copyWith({
    String? status,
    String? answer,
    String? answeredBy,
    int? answeredAt,
  }) => AppInteraction(
    interactionId: interactionId,
    kind: kind,
    prompt: prompt,
    options: options,
    multiSelect: multiSelect,
    allowFreeText: allowFreeText,
    details: details,
    status: status ?? this.status,
    answer: answer ?? this.answer,
    answeredBy: answeredBy ?? this.answeredBy,
    answeredAt: answeredAt ?? this.answeredAt,
    expiresAt: expiresAt,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'interactionId': interactionId,
    'kind': kind,
    'prompt': prompt,
    if (options.isNotEmpty)
      'options': <Map<String, dynamic>>[
        for (final option in options) option.toJson(),
      ],
    if (multiSelect) 'multiSelect': true,
    if (allowFreeText) 'allowFreeText': true,
    if (details != null) 'details': details!.toJson(),
    'status': status,
    if (answer.isNotEmpty) 'answer': answer,
    if (answeredBy.isNotEmpty) 'answeredBy': answeredBy,
    if (answeredAt > 0) 'answeredAt': answeredAt,
    if (expiresAt > 0) 'expiresAt': expiresAt,
  };

  static AppInteraction? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final interactionId = value['interactionId'];
    final prompt = value['prompt'];
    final kindRaw = value['kind'];
    if (interactionId is! String || interactionId.trim().isEmpty) {
      return null;
    }
    final kind = kindRaw is String && kindRaw.trim().isNotEmpty
        ? kindRaw.trim()
        : 'question';
    final rawOptions = value['options'];
    final options = <AppInteractionOption>[];
    if (rawOptions is List) {
      for (final item in rawOptions) {
        final option = AppInteractionOption.tryParse(item);
        if (option != null) {
          options.add(option);
        }
      }
    }
    final statusRaw = value['status'];
    final status = statusRaw is String && statusRaw.trim().isNotEmpty
        ? statusRaw.trim()
        : 'pending';
    return AppInteraction(
      interactionId: interactionId.trim(),
      kind: kind == 'permission' ? 'permission' : 'question',
      prompt: prompt is String ? prompt.trim() : '',
      options: options,
      multiSelect: value['multiSelect'] == true,
      allowFreeText: value['allowFreeText'] == true,
      details: AppInteractionDetails.tryParse(value['details']),
      status: status,
      answer: value['answer'] is String ? '${value['answer']}'.trim() : '',
      answeredBy: value['answeredBy'] is String
          ? '${value['answeredBy']}'.trim()
          : '',
      answeredAt: value['answeredAt'] is num
          ? (value['answeredAt'] as num).toInt()
          : 0,
      expiresAt: value['expiresAt'] is num
          ? (value['expiresAt'] as num).toInt()
          : 0,
    );
  }
}

/// 用户对交互卡的一次回答（`bot_task_input` 的内容）。
class AppInteractionAnswer {
  const AppInteractionAnswer({
    required this.interactionId,
    required this.answer,
    this.byId = '',
  });

  final String interactionId;
  final String answer;
  final String byId;
}

/// 一条交互卡过期事件：服务端判定等待超时后通知执行端。
class AppInteractionExpiry {
  const AppInteractionExpiry({required this.interactionId});

  final String interactionId;
}

/// 执行端输入通道：宿主收到 `bot_task_input` 后把回答投递进来，
/// 调用方（AppInvoker）把回答写入运行中进程的 stdin。
class AppInvokeInputChannel {
  final StreamController<AppInteractionAnswer> _controller =
      StreamController<AppInteractionAnswer>.broadcast();
  final StreamController<AppInteractionExpiry> _expiryController =
      StreamController<AppInteractionExpiry>.broadcast();

  Stream<AppInteractionAnswer> get stream => _controller.stream;

  /// 交互过期流：收到 `bot_task_interaction_expired` 后投递。
  Stream<AppInteractionExpiry> get expirations => _expiryController.stream;

  void answer({
    required String interactionId,
    required String answer,
    String byId = '',
  }) {
    if (_controller.isClosed) {
      return;
    }
    _controller.add(
      AppInteractionAnswer(
        interactionId: interactionId,
        answer: answer,
        byId: byId,
      ),
    );
  }

  void expire({required String interactionId}) {
    if (_expiryController.isClosed) {
      return;
    }
    _expiryController.add(AppInteractionExpiry(interactionId: interactionId));
  }

  Future<void> close() async {
    if (!_controller.isClosed) {
      await _controller.close();
    }
    if (!_expiryController.isClosed) {
      await _expiryController.close();
    }
  }
}
