import 'package:dobuilder_app_kit/models/vault_basis.dart';
import 'package:flutter_test/flutter_test.dart';

/// 「依据」目录的契约测试。
///
/// 保险箱页把两类依据渲染成同一个混合列表，行渲染按 [VaultBasisKind] 穷尽
/// 分派；这里保证每个种类都登记过、没有重复，并且标题与顺序符合预期。
void main() {
  test('每种依据都有且只有一个目录登记', () {
    final kinds = vaultBasisCatalog
        .map((descriptor) => descriptor.kind)
        .toList();

    expect(kinds.toSet(), hasLength(kinds.length), reason: '依据种类不能重复登记');
    expect(kinds.toSet(), VaultBasisKind.values.toSet(), reason: '每个种类都要登记');
    expect(vaultBasisCatalog, hasLength(VaultBasisKind.values.length));
  });

  test('种类、标题与显示顺序保持对应', () {
    expect(vaultBasisDescriptor(VaultBasisKind.folder).title, '文件夹凭据');
    expect(vaultBasisDescriptor(VaultBasisKind.password).title, '密码凭据');

    expect(
      vaultBasisCatalog.first.kind,
      VaultBasisKind.folder,
      reason: '文件夹凭据排在筛选器第一位',
    );
    expect(vaultBasisCatalog.last.kind, VaultBasisKind.password);
  });

  test('并列文案按目录顺序拼装', () {
    expect(vaultBasisTitleSummary(), '文件夹凭据与密码凭据');
  });
}
