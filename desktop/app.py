"""A small local chat window for Claudette; no server listens on the Mac."""
import json
import os
from pathlib import Path
import queue
import shutil
import subprocess
import threading
import time
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

from bridge import MAX_FRAME, Protocol, launch_args, session_env, validate_project


def default_binary():
    for candidate in [Path.home() / ".local/bin/claudette", Path("/opt/homebrew/bin/claudette"),
                      Path("/usr/local/bin/claudette")]:
        if os.access(candidate, os.X_OK):
            return str(candidate)
    return shutil.which("claudette") or ""


class App:
    def __init__(self, root):
        self.root = root
        self.child = self.protocol = None
        self.deadline = 0
        self.closing = False
        self.doctor = False
        self.events = queue.Queue(maxsize=256)
        self.approvals = {}
        self.eofs = set()
        self.outgoing = None
        root.title("Claudette")
        root.geometry("850x670")
        root.minsize(580, 480)
        root.protocol("WM_DELETE_WINDOW", self.shutdown)
        root.columnconfigure(0, weight=1)
        root.rowconfigure(2, weight=1)

        setup = ttk.Frame(root, padding=(18, 12))
        setup.grid(row=0, column=0, sticky="ew")
        setup.columnconfigure(1, weight=1)
        self.fields = {}
        for row, (key, name, initial) in enumerate([
            ("binary", "Claudette 文件", default_binary()),
            ("host", "远端 SSH 主机", ""),
            ("project", "本机项目", ""),
        ]):
            ttk.Label(setup, text=name).grid(row=row, column=0, sticky="w", padx=(0, 10), pady=3)
            field = self.fields[key] = ttk.Entry(setup)
            field.grid(row=row, column=1, sticky="ew", pady=3)
            field.insert(0, initial)
            if key != "host":
                ttk.Button(setup, text="选择", command=lambda k=key: self.pick(k)).grid(row=row, column=2, padx=(8, 0))
        controls = ttk.Frame(setup)
        controls.grid(row=3, column=1, sticky="w", pady=(8, 0))
        self.check = ttk.Button(controls, text="检查连接", command=lambda: self.start(True))
        self.check.pack(side="left")
        self.connect = ttk.Button(controls, text="开始会话", command=lambda: self.start(False))
        self.connect.pack(side="left", padx=6)
        self.stop_button = ttk.Button(controls, text="断开", command=self.stop)
        self.stop_button.pack(side="left")
        self.status = tk.StringVar(value="未连接")
        ttk.Label(root, textvariable=self.status, padding=(18, 0, 18, 8)).grid(row=1, column=0, sticky="w")

        pane = ttk.Frame(root, padding=(18, 0))
        pane.grid(row=2, column=0, sticky="nsew")
        pane.columnconfigure(0, weight=1)
        pane.rowconfigure(0, weight=1)
        self.chat = tk.Text(pane, wrap="word", padx=18, pady=14, state="disabled", spacing3=5,
                            background="#f6f7f9", foreground="#1b2430", relief="flat")
        self.chat.grid(row=0, column=0, sticky="nsew")
        scroll = ttk.Scrollbar(pane, orient="vertical", command=self.chat.yview)
        scroll.grid(row=0, column=1, sticky="ns")
        self.chat.configure(yscrollcommand=scroll.set)
        for tag, color in [("你", "#154ea2"), ("Claude", "#1b2430"), ("状态", "#536174"),
                           ("审批", "#8b4b0d")]:
            self.chat.tag_configure(tag, foreground=color)

        footer = ttk.Frame(root, padding=(18, 12))
        footer.grid(row=3, column=0, sticky="ew")
        footer.columnconfigure(0, weight=1)
        self.input = tk.Text(footer, height=3, wrap="word", padx=8, pady=6)
        self.input.grid(row=0, column=0, sticky="ew")
        self.input.bind("<Command-Return>", self.submit)
        self.input.bind("<Control-Return>", self.submit)
        self.send_button = ttk.Button(footer, text="发送", command=self.submit)
        self.send_button.grid(row=0, column=1, padx=(8, 0), sticky="s")
        self.append("状态", "选择你信任的本机项目与远端。远端可以读取项目资料；批准的命令以本机用户权限运行。")
        self.sync()
        self.root.after(35, self.poll)

    def pick(self, key):
        selected = filedialog.askdirectory() if key == "project" else filedialog.askopenfilename()
        if selected:
            self.fields[key].delete(0, "end")
            self.fields[key].insert(0, selected)

    def append(self, who, text):
        self.chat.configure(state="normal")
        self.chat.insert("end", who + "\n", who)
        self.chat.insert("end", str(text)[:24000] + "\n\n")
        if int(self.chat.index("end-1c").split(".")[0]) > 3000 and not self.approvals:
            self.chat.delete("1.0", "501.0")
        self.chat.configure(state="disabled")
        self.chat.see("end")

    def sync(self):
        connected = self.child is not None
        for button in [self.check, self.connect]:
            button.configure(state="disabled" if connected else "normal")
        self.stop_button.configure(state="normal" if connected else "disabled")
        p = self.protocol
        self.send_button.configure(state="normal" if p and p.ready and not p.busy and not p.finished else "disabled")

    def start(self, doctor):
        if self.child:
            return
        try:
            binary = Path(self.fields["binary"].get()).expanduser().resolve(strict=True)
            if not binary.is_file() or not os.access(binary, os.X_OK):
                raise ValueError("请选择可信且可执行的 Claudette 文件。")
            host = self.fields["host"].get().strip()
            env = session_env(host)
            project = validate_project(self.fields["project"].get())
            if not doctor and not messagebox.askokcancel(
                    "确认会话范围", f"远端：{host}\n本机项目：{project}\n\n远端可读取项目内容。"
                    "批准的命令能以你在本机的权限运行；审批不是系统沙箱。确定开始？", parent=self.root):
                return
            child = subprocess.Popen(launch_args(str(binary), doctor), cwd=project, env=env,
                                     stdin=subprocess.DEVNULL if doctor else subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        except (OSError, ValueError) as e:
            messagebox.showerror("无法启动", str(e), parent=self.root)
            return
        self.child = child
        self.doctor = doctor
        self.deadline = time.monotonic() + (45 if doctor else 90)
        self.status.set("正在检查连接" if doctor else "正在启动远端会话")
        for kind, stream in [("stdout", child.stdout), ("stderr", child.stderr)]:
            threading.Thread(target=self.pump, args=(child, kind, stream), daemon=True).start()
        self.protocol = None if doctor else Protocol(self.send_frame, self.on_event)
        if self.protocol:
            self.outgoing = queue.Queue(maxsize=32)
            threading.Thread(target=self.write_frames, args=(child, self.outgoing), daemon=True).start()
            self.protocol.initialize()
        self.sync()

    def pump(self, child, kind, stream):
        try:
            with stream:
                while data := stream.readline(MAX_FRAME + 1):
                    if len(data) > MAX_FRAME:
                        self.events.put((child, "fatal", "子进程输出超过限制，会话已停止。"))
                        return
                    self.events.put((child, kind, data.decode("utf-8", "replace").rstrip("\r\n")))
        finally:
            self.events.put((child, "eof", kind))

    def send_frame(self, frame):
        if not self.child or not self.outgoing:
            return
        data = (json.dumps(frame, ensure_ascii=True, separators=(",", ":")) + "\n").encode()
        try:
            self.outgoing.put_nowait(data)
        except queue.Full:
            self.root.after_idle(lambda: self.on_event("fatal", "发送队列已满，会话已断开。"))

    def write_frames(self, child, outgoing):
        try:
            with child.stdin:
                while child.poll() is None:
                    try:
                        data = outgoing.get(timeout=0.2)
                    except queue.Empty:
                        continue
                    child.stdin.write(data)
                    child.stdin.flush()
        except (OSError, ValueError):
            self.events.put((child, "fatal", "连接已经断开，消息可能未发出。"))

    def submit(self, _event=None):
        value = self.input.get("1.0", "end-1c").strip()
        if len(value) > 12000:
            self.append("状态", "单条消息最多 12,000 字符。")
        elif self.protocol and self.protocol.prompt(value):
            self.append("你", value)
            self.input.delete("1.0", "end")
        self.sync()
        return "break"

    def approval(self, rid, tool, detail):
        self.append("审批", f"{tool} 要在本机执行。请核对以下请求：\n{detail}")
        self.chat.configure(state="normal")
        row = ttk.Frame(self.chat)
        for yes, title in [(True, "仅允许这一次"), (False, "拒绝")]:
            ttk.Button(row, text=title, command=lambda a=yes: self.decide(rid, a)).pack(side="left", padx=(0, 6))
        self.approvals[rid] = row
        self.chat.window_create("end-1c", window=row)
        self.chat.insert("end", "\n\n")
        self.chat.configure(state="disabled")
        self.chat.see("end")

    def decide(self, rid, yes):
        if self.protocol and self.protocol.approve(rid, yes):
            self.append("状态", "已发送单次授权。" if yes else "已拒绝。")

    def on_event(self, name, value):
        if name == "approval":
            self.approval(*value)
        elif name == "clear":
            row = self.approvals.pop(value, None)
            if row:
                row.destroy()
        elif name == "state":
            self.status.set(value)
            if self.protocol and self.protocol.ready and not self.protocol.finished:
                self.deadline = 0
        elif name == "assistant":
            self.append("Claude", value)
        elif name in {"notice", "fatal"}:
            self.append("状态", value)
            if name == "fatal":
                self.stop()
        self.sync()

    def poll(self):
        for _ in range(60):
            try:
                child, kind, data = self.events.get_nowait()
            except queue.Empty:
                break
            if child is not self.child:
                continue
            if kind == "eof":
                self.eofs.add(data)
            elif kind == "fatal":
                self.on_event(kind, data)
            elif kind == "stderr" or self.doctor:
                if data:
                    self.append("状态", data)
            elif self.protocol and data:
                try:
                    frame = json.loads(data)
                except (ValueError, RecursionError):
                    self.on_event("fatal", "Claudette 返回了无法识别的会话数据。")
                else:
                    self.protocol.inbound(frame)
        if self.child:
            result = self.child.poll()
            if result is not None and len(self.eofs) == 2:
                if self.protocol:
                    self.protocol.close()
                self.child = self.protocol = self.outgoing = None
                self.deadline = 0
                self.status.set(("连接检查通过" if self.doctor else "会话已结束") if result == 0 else f"已退出（{result}）")
                self.eofs.clear()
                self.sync()
            elif self.deadline and time.monotonic() >= self.deadline:
                self.append("状态", "启动或连接检查超时。")
                self.stop()
        if self.closing and not self.child:
            self.root.destroy()
        else:
            self.root.after(35, self.poll)

    def stop(self):
        if self.protocol:
            self.protocol.close()
        if self.child and self.child.poll() is None:
            self.status.set("正在断开")
            self.deadline = 0
            self.child.terminate()
            self.root.after(8000, self.force_stop, self.child)
        self.sync()

    def force_stop(self, child):
        if child is self.child and child.poll() is None:
            child.kill()

    def shutdown(self):
        self.closing = True
        self.stop()


def main():
    root = tk.Tk()
    App(root)
    root.mainloop()


if __name__ == "__main__":
    main()
