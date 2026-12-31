import { asset } from '@kit.AssetStoreKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { DbStore } from '../store/DbStore';
import { utf8Bytes, utf8Text } from './HubCrypto';

const HUB_IDENTITY_ASSET_ALIAS: string = 'lgroup_hub_identity_v1';
const HUB_EPOCH_ASSET_ALIAS: string = 'lgroup_hub_epoch_v1';
const HUB_IDENTITY_MIGRATED_KEY: string = 'hubIdentityAssetMigrated';
const LEGACY_SIGNING_SEED: string = 'hubSigningSeed';
const LEGACY_AGREEMENT_SEED: string = 'hubAgreementSeed';
const LEGACY_SIGNING_PUB: string = 'hubSigningPub';
const LEGACY_AGREEMENT_PUB: string = 'hubAgreementPub';
const LEGACY_LAST_SEEN_EPOCH_KEY: string = 'hubLastSeenEpoch';
const LEGACY_LAST_SEEN_EPOCH_HUB_KEY: string = 'hubLastSeenEpochHubId';

export class HubEpochBinding {
  hubId: string = '';
  lastSeenEpoch: number = 0;
  updatedAt: number = 0;

  isValid(): boolean {
    return this.hubId.length > 0 && this.lastSeenEpoch > 0;
  }
}

export class HubIdentityRecord {
  signingSeed: string = '';
  agreementSeed: string = '';
  signingPublic: string = '';
  agreementPublic: string = '';

  isValid(): boolean {
    return this.signingSeed.length > 0 && this.agreementSeed.length > 0 &&
      this.signingPublic.length > 0 && this.agreementPublic.length > 0;
  }
}

/**
 * Hub 设备密钥（Ed25519 签名 + X25519 协商）安全存储。
 *
 * - 优先使用 HarmonyOS Asset Store Kit（系统级加密资产仓，API 11+，本工程兼容 API 24）；
 * - 旧版 preferences（`hubSigningSeed` 等）保留一次性迁移与兼容读取：首次读到旧数据会
 *   写入 Asset 并标记 `hubIdentityAssetMigrated=1`，旧数据本身保留用于旧安装兼容/回退；
 * - Asset 不可用（服务异常/设备不支持）时显式回退 preferences 并在日志/文档说明，
 *   不伪造加密存储。
 */
export class HubKeyStore {
  private store: DbStore;
  private assetReadOk: boolean = false;
  private assetAvailable: boolean = true;

  constructor(store: DbStore) {
    this.store = store;
  }

  /** 最近一次 Asset 操作是否失败并回退 preferences（诊断用）。 */
  availability(): string {
    return this.assetAvailable ? 'asset' : 'preferences-fallback';
  }

  async load(): Promise<HubIdentityRecord | null> {
    const fromAsset = this.readAsset();
    if (fromAsset !== null && fromAsset.isValid()) {
      this.assetReadOk = true;
      return fromAsset;
    }
    const legacy = await this.readLegacyPreferences();
    if (legacy !== null && legacy.isValid()) {
      const migrated = this.writeAsset(legacy);
      if (migrated) {
        await this.store.putString(HUB_IDENTITY_MIGRATED_KEY, '1');
      }
      return legacy;
    }
    return null;
  }

  async save(record: HubIdentityRecord): Promise<void> {
    if (!record.isValid()) {
      return;
    }
    const saved = this.writeAsset(record);
    if (saved) {
      await this.store.putString(HUB_IDENTITY_MIGRATED_KEY, '1');
      return;
    }
    await this.writeLegacyPreferences(record);
  }

  /**
   * 读取 lastSeenEpoch（绑定 hubId）：优先 Asset Store（防本地 preferences 被直接改写），
   * Asset 不可用时回退 preferences；Hub ID 不匹配视为无记录。
   */
  async loadEpochBinding(): Promise<HubEpochBinding | null> {
    const fromAsset = this.readEpochAsset();
    if (fromAsset !== null && fromAsset.isValid()) {
      return fromAsset;
    }
    const hubId = await this.store.getString(LEGACY_LAST_SEEN_EPOCH_HUB_KEY);
    const epoch = await this.store.getNumber(LEGACY_LAST_SEEN_EPOCH_KEY);
    const binding = new HubEpochBinding();
    binding.hubId = hubId;
    binding.lastSeenEpoch = epoch;
    if (!binding.isValid()) {
      return null;
    }
    const migrated = this.writeEpochAsset(binding);
    if (migrated) {
      await this.store.putString(HUB_IDENTITY_MIGRATED_KEY, '1');
    }
    return binding;
  }

  async saveEpochBinding(binding: HubEpochBinding): Promise<void> {
    if (binding.hubId.length === 0 || binding.lastSeenEpoch <= 0) {
      return;
    }
    this.writeEpochAsset(binding);
    await this.store.putString(LEGACY_LAST_SEEN_EPOCH_HUB_KEY, binding.hubId);
    await this.store.putNumber(LEGACY_LAST_SEEN_EPOCH_KEY, binding.lastSeenEpoch);
  }

  private readEpochAsset(): HubEpochBinding | null {
    if (!this.assetAvailable) {
      return null;
    }
    try {
      const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
      query.set(asset.Tag.ALIAS, utf8Bytes(HUB_EPOCH_ASSET_ALIAS));
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const rows = asset.querySync(query);
      if (rows === null || rows.length === 0) {
        return null;
      }
      const rawSecret = rows[0].get(asset.Tag.SECRET);
      if (!(rawSecret instanceof Uint8Array)) {
        return null;
      }
      const decoded = JSON.parse(utf8Text(rawSecret as Uint8Array)) as Record<string, Object>;
      const binding = new HubEpochBinding();
      binding.hubId = this.recordText(decoded, 'hubId');
      const epochValue = decoded['lastSeenEpoch'];
      binding.lastSeenEpoch = typeof epochValue === 'number' ? epochValue : 0;
      const updatedValue = decoded['updatedAt'];
      binding.updatedAt = typeof updatedValue === 'number' ? updatedValue : 0;
      return binding;
    } catch (err) {
      const error = err as BusinessError;
      const code = typeof error.code === 'number' ? error.code : 0;
      if (code !== 24000002) {
        this.assetAvailable = false;
      }
      return null;
    }
  }

  private writeEpochAsset(binding: HubEpochBinding): boolean {
    if (!this.assetAvailable) {
      return false;
    }
    try {
      const payload: Record<string, Object> = {
        'hubId': binding.hubId,
        'lastSeenEpoch': binding.lastSeenEpoch,
        'updatedAt': binding.updatedAt
      };
      const attrs: asset.AssetMap = new Map<asset.Tag, asset.Value>();
      attrs.set(asset.Tag.ALIAS, utf8Bytes(HUB_EPOCH_ASSET_ALIAS));
      attrs.set(asset.Tag.SECRET, utf8Bytes(JSON.stringify(payload)));
      attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      attrs.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      attrs.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
      attrs.set(asset.Tag.DATA_LABEL_NORMAL_1, utf8Bytes('hub-epoch-v1'));
      asset.addSync(attrs);
      return true;
    } catch (err) {
      this.assetAvailable = false;
      return false;
    }
  }

  private async readLegacyPreferences(): Promise<HubIdentityRecord | null> {
    const signingSeed = await this.store.getString(LEGACY_SIGNING_SEED);
    const agreementSeed = await this.store.getString(LEGACY_AGREEMENT_SEED);
    const signingPublic = await this.store.getString(LEGACY_SIGNING_PUB);
    const agreementPublic = await this.store.getString(LEGACY_AGREEMENT_PUB);
    const record = new HubIdentityRecord();
    record.signingSeed = signingSeed;
    record.agreementSeed = agreementSeed;
    record.signingPublic = signingPublic;
    record.agreementPublic = agreementPublic;
    if (!record.isValid()) {
      return null;
    }
    return record;
  }

  private async writeLegacyPreferences(record: HubIdentityRecord): Promise<void> {
    await this.store.putString(LEGACY_SIGNING_SEED, record.signingSeed);
    await this.store.putString(LEGACY_AGREEMENT_SEED, record.agreementSeed);
    await this.store.putString(LEGACY_SIGNING_PUB, record.signingPublic);
    await this.store.putString(LEGACY_AGREEMENT_PUB, record.agreementPublic);
  }

  private readAsset(): HubIdentityRecord | null {
    if (!this.assetAvailable) {
      return null;
    }
    try {
      const query: asset.AssetMap = new Map<asset.Tag, asset.Value>();
      query.set(asset.Tag.ALIAS, utf8Bytes(HUB_IDENTITY_ASSET_ALIAS));
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const rows = asset.querySync(query);
      if (rows === null || rows.length === 0) {
        return null;
      }
      const row = rows[0];
      const rawSecret = row.get(asset.Tag.SECRET);
      if (!(rawSecret instanceof Uint8Array)) {
        return null;
      }
      const text = utf8Text(rawSecret as Uint8Array);
      const decoded = JSON.parse(text) as Record<string, Object>;
      const record = new HubIdentityRecord();
      record.signingSeed = this.recordText(decoded, 'signingSeed');
      record.agreementSeed = this.recordText(decoded, 'agreementSeed');
      record.signingPublic = this.recordText(decoded, 'signingPublic');
      record.agreementPublic = this.recordText(decoded, 'agreementPublic');
      return record;
    } catch (err) {
      const error = err as BusinessError;
      const code = typeof error.code === 'number' ? error.code : 0;
      if (code !== 24000002) {
        this.assetAvailable = false;
      }
      return null;
    }
  }

  private writeAsset(record: HubIdentityRecord): boolean {
    if (!this.assetAvailable) {
      return false;
    }
    try {
      const payload: Record<string, Object> = {
        'signingSeed': record.signingSeed,
        'agreementSeed': record.agreementSeed,
        'signingPublic': record.signingPublic,
        'agreementPublic': record.agreementPublic
      };
      const attrs: asset.AssetMap = new Map<asset.Tag, asset.Value>();
      attrs.set(asset.Tag.ALIAS, utf8Bytes(HUB_IDENTITY_ASSET_ALIAS));
      attrs.set(asset.Tag.SECRET, utf8Bytes(JSON.stringify(payload)));
      attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      attrs.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      attrs.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
      attrs.set(asset.Tag.DATA_LABEL_NORMAL_1, utf8Bytes('hub-identity-v1'));
      asset.addSync(attrs);
      return true;
    } catch (err) {
      this.assetAvailable = false;
      return false;
    }
  }

  private recordText(raw: Record<string, Object>, key: string): string {
    const value = raw[key];
    if (typeof value === 'string') {
      return value;
    }
    return '';
  }
}
