"""Local GUI host for Claudette's v0.3 stream-json session."""
import json
import os
from pathlib import Path
import re

MAX_FRAME = 2 * 1024 * 1024
MUTATIONS = {"Bash", "Edit", "Write", "NotebookEdit"}
TOOLS = "Read,Glob,Grep,Bash,Edit,Write,NotebookEdit,ToolSearch"
ASK = {"permissions": {"ask": ["mcp__cc__" + tool for tool in sorted(MUTATIONS)]}}


def launch_args(binary, doctor=False):
    if doctor:
        return [binary, "+doctor"]
    return [binary, "-p", "--input-format=stream-json", "--output-format=stream-json",
            "--verbose", "--permission-prompt-tool=stdio", "--permission-mode=default",
            "--setting-sources=", "--strict-mcp-config", "--tools=" + TOOLS,
            "--settings=" + json.dumps(ASK, separators=(",", ":"))]


def session_env(host, environ=None):
    if not re.fullmatch(r"(?:[A-Za-z0-9_.][A-Za-z0-9_.-]*@)?[A-Za-z0-9][A-Za-z0-9_.-]{0,252}", host):
        raise ValueError("请输入 SSH 主机名、IPv4 或 SSH 别名；端口请在 SSH 配置里指定。")
    env = os.environ if environ is None else environ
    keep = {"HOME", "USER", "LOGNAME", "SHELL", "SSH_AUTH_SOCK", "TMPDIR", "PATH"}
    out = {k: v for k, v in env.items() if k in keep}
    out.update(CLAUDETTE_HOST=host, CLAUDETTE_PREFIX="+", CLAUDETTE_FORWARD_CLAUDE_ENV="false",
               CLAUDETTE_FORWARD_ENV=",", CLAUDETTE_LOG="/dev/null", CLAUDETTE_BROWSER="none",
               CLAUDETTE_SSH="/usr/bin/ssh -oBatchMode=yes -oStrictHostKeyChecking=yes -oConnectTimeout=10 -oForwardAgent=no",
               LANG="en_US.UTF-8")
    return out


def validate_project(path):
    if not path.strip():
        raise ValueError("请选择本机项目文件夹。")
    p = Path(path).expanduser().resolve(strict=True)
    if not p.is_dir() or p == Path.home().resolve() or p.parent == p:
        raise ValueError("请选择具体项目文件夹，不要选择整个主目录或磁盘。")
    return str(p)


def control_response(rid, answer=None, error=None):
    response = {"request_id": rid, "subtype": "error" if error else "success"}
    response["error" if error else "response"] = error or answer
    return {"type": "control_response", "response": response}


class Protocol:
    def __init__(self, send, emit):
        self.send = send
        self.emit = emit
        self.pending = {}
        self.seen = set()
        self.ready = False
        self.finished = False
        self.busy = False

    def initialize(self):
        self.send({"type": "control_request", "request_id": "desktop-init",
                   "request": {"subtype": "initialize", "sdkMcpServers": []}})

    def prompt(self, message):
        if not self.ready or self.finished or self.busy or not message.strip():
            return False
        self.send({"type": "user", "session_id": "", "parent_tool_use_id": None,
                   "message": {"role": "user", "content": [{"type": "text", "text": message}]}})
        self.busy = True
        self.emit("state", "Claude 正在处理")
        return True

    def approve(self, rid, yes):
        if rid not in self.pending or self.finished:
            return False
        data = self.pending.pop(rid)
        result = {"behavior": "allow", "updatedInput": data} if yes else {
            "behavior": "deny", "message": "User declined this operation in Claudette Desktop."}
        self.send(control_response(rid, result))
        self.emit("clear", rid)
        self.emit("state", "Claude 正在处理")
        return True

    def close(self):
        self.finished = True
        self.busy = False
        for rid in self.pending:
            self.emit("clear", rid)
        self.pending.clear()

    def inbound(self, frame):
        if self.finished or not isinstance(frame, dict):
            return
        kind = frame.get("type")
        if kind == "control_response":
            r = frame.get("response")
            if isinstance(r, dict) and r.get("request_id") == "desktop-init":
                if r.get("subtype") != "success":
                    self.emit("fatal", "会话初始化失败：" + str(r.get("error", "未知错误")))
                elif not self.ready:
                    self.ready = True
                    self.emit("state", "已连接，可以发消息")
        elif kind == "control_cancel_request":
            rid = frame.get("request_id")
            if isinstance(rid, str) and self.pending.pop(rid, None) is not None:
                self.emit("clear", rid)
                if not self.pending:
                    self.emit("state", "Claude 正在处理")
        elif kind == "control_request":
            rid = frame.get("request_id")
            if not isinstance(rid, str) or not rid or len(rid) > 128 or rid in self.seen:
                return
            self.seen.add(rid)
            if len(self.seen) > 4096:
                self.emit("fatal", "该会话的控制请求过多，请重新连接。")
                return
            req = frame.get("request")
            req = req if isinstance(req, dict) else {}
            subtype = req.get("subtype")
            if subtype != "can_use_tool":
                self.send(control_response(rid, error="Unsupported desktop control request"))
                return
            tool, data = req.get("tool_name"), req.get("input")
            if (self.ready and self.busy and isinstance(tool, str) and tool in MUTATIONS
                    and isinstance(data, dict) and len(self.pending) < 8):
                detail = json.dumps(data, ensure_ascii=False, indent=2)
                if len(detail) <= 20000:
                    self.pending[rid] = data
                    self.emit("approval", (rid, tool, detail))
                    self.emit("state", "等待你审批")
                    return
            self.send(control_response(rid, {"behavior": "deny",
                                              "message": "Request is not eligible for one-time desktop approval."}))
        elif kind == "assistant":
            content = frame.get("message")
            content = content.get("content") if isinstance(content, dict) else None
            if isinstance(content, list):
                for block in content:
                    if isinstance(block, dict) and block.get("type") == "text" and isinstance(block.get("text"), str):
                        self.emit("assistant", block["text"])
        elif kind == "result":
            if frame.get("is_error") or str(frame.get("subtype", "")).startswith("error"):
                text = frame.get("errors") or frame.get("result") or frame.get("subtype") or "未知错误"
                self.emit("notice", str(text))
            for rid in tuple(self.pending):
                self.emit("clear", rid)
            self.pending.clear()
            self.busy = False
            self.emit("state", "已连接，可以发消息" if self.ready else "等待初始化")
