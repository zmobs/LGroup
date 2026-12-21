import { DbCapabilitySpec, DbFrame, DbLlmConfig, DbParseRaw } from '../common/DbTypes';
import { dbClip, dbExtractJson } from '../common/DbFormat';
import { DbLlm } from '../net/DbLlm';
import { DbLink } from '../net/DbLink';
import { DbProtocol } from '../protocol/DbProtocol';

export class DbAgent {
  private link: DbLink = new DbLink();
  private configProvider: () => DbLlmConfig = () => new DbLlmConfig();

  onNotice: (message: string) => void = () => {};
  onError: (message: string) => void = () => {};

  constructor(link: DbLink, configProvider: () => DbLlmConfig) {
    this.link = link;
    this.configProvider = configProvider;
  }

  async handleParse(frame: DbFrame): Promise<void> {
    const parseId = frame.parseId ?? '';
    if (parseId.length === 0) {
      return;
    }
    const config = this.configProvider();
    if (!config.isConfigured()) {
      this.link.sendRaw(DbProtocol.botParseError(
        parseId,
        '主终端尚未配置大模型：请到设置里填写 OpenAI 兼容接口、模型与 Key'
      ));
      return;
    }
    const instruction = frame.instruction ?? '';
    if (instruction.trim().length === 0) {
      this.link.sendRaw(DbProtocol.botParseError(parseId, '指令为空'));
      return;
    }
    this.onNotice('正在解析：' + dbClip(instruction, 40));
    const result = await DbLlm.parse(config, this.buildSystemPrompt(frame), this.buildUserPrompt(frame));
    if (!result.ok) {
      this.link.sendRaw(DbProtocol.botParseError(parseId, result.error));
      this.onError(result.error);
      return;
    }
    this.applyDecision(parseId, frame, result.text);
  }

  private applyDecision(parseId: string, frame: DbFrame, rawText: string): void {
    let decision: DbParseRaw;
    try {
      decision = JSON.parse(dbExtractJson(rawText)) as DbParseRaw;
    } catch (err) {
      this.link.sendRaw(DbProtocol.botParseError(parseId, '大模型返回的不是有效 JSON'));
      return;
    }
    const type = decision.type ?? '';
    if (type === 'reply') {
      const text = (decision.text ?? '').trim();
      if (text.length === 0) {
        this.link.sendRaw(DbProtocol.botParseError(parseId, '大模型没有给出回复内容'));
        return;
      }
      this.link.sendRaw(DbProtocol.botParseReply(parseId, text));
      return;
    }
    if (type === 'error') {
      const text = (decision.text ?? '').trim();
      this.link.sendRaw(DbProtocol.botParseError(
        parseId,
        text.length > 0 ? text : '无法完成这条指令'
      ));
      return;
    }
    if (type === 'command') {
      this.dispatchCommand(parseId, frame, decision);
      return;
    }
    if (type === 'action') {
      this.dispatchAction(parseId, frame, decision);
      return;
    }
    this.link.sendRaw(DbProtocol.botParseError(parseId, '大模型返回的动作类型无法识别'));
  }

  private dispatchCommand(parseId: string, frame: DbFrame, decision: DbParseRaw): void {
    if (!this.hasCapability(frame, 'runtime.run')) {
      this.link.sendRaw(DbProtocol.botParseError(
        parseId,
        '目标设备没有开放 shell 执行能力（runtime.run）'
      ));
      return;
    }
    const command = (decision.command ?? '').trim();
    if (command.length === 0) {
      this.link.sendRaw(DbProtocol.botParseError(parseId, '大模型没有给出命令内容'));
      return;
    }
    const rawTimeout = decision.timeoutSec ?? 120;
    let timeoutSec = 120;
    if (typeof rawTimeout === 'number' && rawTimeout >= 5 && rawTimeout <= 1800) {
      timeoutSec = Math.floor(rawTimeout);
    }
    const cwd = (decision.cwd ?? '').trim();
    const args: Record<string, Object> = {
      'mode': 'write',
      'timeoutMs': timeoutSec * 1000
    };
    if (cwd.length > 0) {
      args['cwd'] = cwd;
    }
    const script = 'const r = await app.exec.script("bash", ' + JSON.stringify(command) + ');\n' +
      'return {exitCode: r.exitCode, stdout: r.stdout, stderr: r.stderr, ' +
      'truncated: r.truncated === true};';
    const note = (decision.note ?? '').trim();
    const reason = note.length > 0 ? note : ('主终端解析：' + dbClip(command, 80));
    this.link.sendRaw(DbProtocol.botParseAction(parseId, 'runtime.run', args, script, reason));
    this.onNotice('已派发命令：' + dbClip(command, 40));
  }

  private dispatchAction(parseId: string, frame: DbFrame, decision: DbParseRaw): void {
    const actionId = (decision.action ?? '').trim();
    if (actionId.length === 0) {
      this.link.sendRaw(DbProtocol.botParseError(parseId, '大模型没有给出动作 id'));
      return;
    }
    if (!this.hasCapability(frame, actionId)) {
      this.link.sendRaw(DbProtocol.botParseError(
        parseId,
        '目标设备没有开放能力 ' + actionId
      ));
      return;
    }
    const args: Record<string, Object> = decision.args ?? {};
    const note = (decision.note ?? '').trim();
    const reason = note.length > 0 ? note : ('主终端解析：' + actionId);
    this.link.sendRaw(DbProtocol.botParseAction(parseId, actionId, args, '', reason));
    this.onNotice('已派发动作：' + actionId);
  }

  private hasCapability(frame: DbFrame, actionId: string): boolean {
    const specs = frame.capabilities ?? [];
    for (let i = 0; i < specs.length; i++) {
      if ((specs[i].id ?? '') === actionId) {
        return true;
      }
    }
    return false;
  }

  private buildSystemPrompt(frame: DbFrame): string {
    let prompt = '你是 DoBuilder 鸿蒙主终端上的任务调度员：把用户的一句需求拆成一个设备动作，' +
      '交给目标设备「' + (frame.targetName ?? '分身') + '」执行。\n';
    prompt = prompt + '只能输出一个 JSON 对象，不要输出解释或 Markdown。\n';
    prompt = prompt + '可用输出格式：\n';
    prompt = prompt + '1) 执行 shell 命令：{"type":"command","command":"<完整命令>","cwd":"<可选绝对路径>",' +
      '"timeoutSec":120,"note":"<一句话说明>"}\n';
    prompt = prompt + '2) 调用结构化能力：{"type":"action","action":"<能力 id>","args":{...},"note":"<一句话说明>"}\n';
    prompt = prompt + '3) 不需要执行、只需回复：{"type":"reply","text":"<回复内容>"}\n';
    prompt = prompt + '4) 无法完成：{"type":"error","text":"<原因>"}\n';
    prompt = prompt + '规则：\n';
    prompt = prompt + '- 只能使用下面列出的能力 id，不要编造。\n';
    prompt = prompt + '- 一次只给一个动作；需要多条命令时选最关键的一条，并在 note 里说明还可以继续。\n';
    prompt = prompt + '- 不要碰凭据、密钥、系统备份目录等敏感内容。\n';
    prompt = prompt + '- 平台：' + (frame.targetPlatform ?? '未知') + '；审批模式：' +
      (frame.approvalMode ?? 'confirm') + '。\n';
    const specs = frame.capabilities ?? [];
    if (specs.length > 0) {
      prompt = prompt + '设备开放的能力：\n';
      for (let i = 0; i < specs.length; i++) {
        prompt = prompt + '- ' + (specs[i].id ?? '') +
          ((specs[i].write === true) ? '（写操作）' : '') + '：' +
          (specs[i].description ?? '') + '\n';
      }
    } else {
      prompt = prompt + '目标设备没有开放任何能力。\n';
    }
    const policy = frame.runtimePolicy;
    if (policy !== undefined) {
      prompt = prompt + '设备运行时策略：' + JSON.stringify(policy) + '\n';
    }
    return prompt;
  }

  private buildUserPrompt(frame: DbFrame): string {
    let prompt = '用户指令：' + (frame.instruction ?? '') + '\n';
    const context = frame.context ?? [];
    if (context.length > 0) {
      prompt = prompt + '最近聊天记录：\n';
      const start = context.length > 12 ? context.length - 12 : 0;
      for (let i = start; i < context.length; i++) {
        prompt = prompt + dbClip(context[i], 300) + '\n';
      }
    }
    return prompt;
  }
}
