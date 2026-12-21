import 'package:flutter/material.dart';

/// 保险箱「依据」的种类。
///
/// 依据是保险箱内容的上位概念：凡是用户需要依赖、由保险箱加密保管、解锁后
/// 以某种方式取用的东西，都是一条依据。它目前**不是一张表、也不是一种存储
/// 格式**，而是「种类 + 展示元数据」的目录——两种依据的实际存储完全不同：
///
/// - [VaultBasisKind.folder]：文件夹凭据。整个目录加密托管在 `vault_folders/`，
///   解锁期间以明文工作目录交给外部软件读写（`services/vault/`）。
/// - [VaultBasisKind.password]：密码凭据。逐条账号 / 邮箱 / 密码，存在
///   SQLCipher 数据库的 `password_entries` 表里；`title` 是服务名称，同名记录
///   在保险箱列表按服务分组展示，服务再归入用户自建的凭据分组
///   （`group_name` 列，空串 = 未分组）。自定义 key-value 选项与密钥项存
///   `options` 列，只在本机保管，不提供对外读取通道。
///
/// 存储仍按种类分开，但**列表是统一的**：保险箱页把两类依据渲染成同一个
/// 混合列表（`widgets/vault_mixed_list.dart`），行模型 `VaultListRow` 按
/// 种类分派，顶部筛选器可以只看其中一种。搜索同样跨种类：密码按账号字段
/// 搜（数据库侧过滤），文件夹按显示名搜（服务侧过滤）。
///
/// ## 新增一种依据时要做的事
///
/// 1. 在 [VaultBasisKind] 加枚举值，并在 [vaultBasisCatalog] 登记标题、图标与
///    显示顺序；
/// 2. 在 `widgets/vault_mixed_list.dart` 的行渲染 switch 补分支
///    （漏了编译不过，和导航分区是同一套约定）；
/// 3. 需要持久化时补模型 / 仓库；需要备份时补 `BackupItemKind`、扫描与原样恢复；
/// 4. 同步更新 `doc/vault-basis.md` 与 `test/vault_basis_test.dart`。
enum VaultBasisKind { folder, password }

/// 一种依据的展示元数据。
///
/// [title] 是这类依据在 UI 上的唯一称呼来源：页面副标题、分区标题、解锁提示、
/// Agent 手册都从这里取，避免同一类东西在多处出现不同叫法。
class VaultBasisDescriptor {
  const VaultBasisDescriptor({
    required this.kind,
    required this.title,
    required this.icon,
  });

  final VaultBasisKind kind;

  /// 这类依据在界面上的名称，例如「文件夹凭据」「密码凭据」。
  final String title;

  final IconData icon;
}

/// 保险箱页的类型登记与顺序，唯一数据源。
///
/// 顺序即筛选器与显示顺序；标题改一处，页面、弹窗、解锁提示与 Agent 手册
/// 一起变。
const List<VaultBasisDescriptor> vaultBasisCatalog = <VaultBasisDescriptor>[
  VaultBasisDescriptor(
    kind: VaultBasisKind.folder,
    title: '文件夹凭据',
    icon: Icons.folder_copy_outlined,
  ),
  VaultBasisDescriptor(
    kind: VaultBasisKind.password,
    title: '密码凭据',
    icon: Icons.key_outlined,
  ),
];

/// 取某一种依据的元数据。
///
/// 目录里缺项说明登记漏了；`test/vault_basis_test.dart` 会先失败，这里再抛错
/// 兜底，避免界面静默少一块。
VaultBasisDescriptor vaultBasisDescriptor(VaultBasisKind kind) {
  for (final descriptor in vaultBasisCatalog) {
    if (descriptor.kind == kind) {
      return descriptor;
    }
  }
  throw StateError('依据目录缺少 ${kind.name} 的登记');
}

/// 「文件夹凭据与密码凭据」这类并列文案的统一拼装处。
String vaultBasisTitleSummary() =>
    vaultBasisCatalog.map((descriptor) => descriptor.title).join('与');
