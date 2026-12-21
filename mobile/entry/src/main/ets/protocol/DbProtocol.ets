export class DbProtocol {
  static authChat(terminalId: string, token: string, room: string, displayName: string): string {
    const frame: Record<string, Object> = {
      'type': 'auth',
      'terminalId': terminalId,
      'token': token,
      'room': room,
      'role': 'chat',
      'displayName': displayName,
      'avatar': ''
    };
    return JSON.stringify(frame);
  }

  static authAgent(
    terminalId: string,
    token: string,
    room: string,
    deviceName: string,
    platform: string,
    version: string
  ): string {
    const device: Record<string, Object> = {
      'name': deviceName,
      'platform': platform,
      'artifact': 'primary',
      'version': version,
      'capabilities': [],
      'capabilitySpecs': [],
      'writeCapabilities': []
    };
    const frame: Record<string, Object> = {
      'type': 'auth',
      'terminalId': terminalId,
      'token': token,
      'room': room,
      'role': 'agent',
      'displayName': '',
      'avatar': '',
      'device': device
    };
    return JSON.stringify(frame);
  }

  static ping(): string {
    const frame: Record<string, Object> = {
      'type': 'ping'
    };
    return JSON.stringify(frame);
  }

  static message(text: string, id: string): string {
    const frame: Record<string, Object> = {
      'type': 'message',
      'text': text,
      'id': id
    };
    return JSON.stringify(frame);
  }

  static history(before: number, limit: number): string {
    const frame: Record<string, Object> = {
      'type': 'history',
      'before': before,
      'limit': limit
    };
    return JSON.stringify(frame);
  }

  static controlTakeover(epoch: number): string {
    const frame: Record<string, Object> = {
      'type': 'control.takeover'
    };
    if (epoch > 0) {
      frame['epoch'] = epoch;
    }
    return JSON.stringify(frame);
  }

  static controlRelease(): string {
    const frame: Record<string, Object> = {
      'type': 'control.release'
    };
    return JSON.stringify(frame);
  }

  static controlStateRequest(): string {
    const frame: Record<string, Object> = {
      'type': 'control.state'
    };
    return JSON.stringify(frame);
  }

  static confirmResponse(confirmId: string, approved: boolean): string {
    const frame: Record<string, Object> = {
      'type': 'bot_confirm_response',
      'id': confirmId,
      'approved': approved
    };
    return JSON.stringify(frame);
  }

  static botParseError(parseId: string, error: string): string {
    const frame: Record<string, Object> = {
      'type': 'bot_parse_result',
      'parseId': parseId,
      'error': error
    };
    return JSON.stringify(frame);
  }

  static botParseReply(parseId: string, reply: string): string {
    const frame: Record<string, Object> = {
      'type': 'bot_parse_result',
      'parseId': parseId,
      'reply': reply
    };
    return JSON.stringify(frame);
  }

  static botParseAction(
    parseId: string,
    actionId: string,
    args: Record<string, Object>,
    script: string,
    reason: string
  ): string {
    const frame: Record<string, Object> = {
      'type': 'bot_parse_result',
      'parseId': parseId,
      'actionId': actionId,
      'args': args,
      'reason': reason
    };
    if (script.length > 0) {
      frame['script'] = script;
    }
    return JSON.stringify(frame);
  }

  static read(lastSeq: number): string {
    const frame: Record<string, Object> = {
      'type': 'read',
      'lastSeq': lastSeq
    };
    return JSON.stringify(frame);
  }
}
