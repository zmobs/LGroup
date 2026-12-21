import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

export class DbStore {
  private pref: preferences.Preferences | null = null;

  async init(context: common.Context): Promise<void> {
    try {
      this.pref = await preferences.getPreferences(context, 'dobuilder_mobile');
    } catch (err) {
      this.pref = null;
    }
  }

  async getString(key: string): Promise<string> {
    if (this.pref === null) {
      return '';
    }
    try {
      const value = await this.pref.get(key, '');
      if (typeof value === 'string') {
        return value;
      }
    } catch (err) {
      return '';
    }
    return '';
  }

  async getNumber(key: string): Promise<number> {
    if (this.pref === null) {
      return 0;
    }
    try {
      const value = await this.pref.get(key, 0);
      if (typeof value === 'number') {
        return value;
      }
    } catch (err) {
      return 0;
    }
    return 0;
  }

  async putString(key: string, value: string): Promise<void> {
    if (this.pref === null) {
      return;
    }
    try {
      await this.pref.put(key, value);
      await this.pref.flush();
    } catch (err) {
      return;
    }
  }

  async putNumber(key: string, value: number): Promise<void> {
    if (this.pref === null) {
      return;
    }
    try {
      await this.pref.put(key, value);
      await this.pref.flush();
    } catch (err) {
      return;
    }
  }

  async remove(key: string): Promise<void> {
    if (this.pref === null) {
      return;
    }
    try {
      await this.pref.delete(key);
      await this.pref.flush();
    } catch (err) {
      return;
    }
  }
}
