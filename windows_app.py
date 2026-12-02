"""Windows desktop entry point for Lab Med Capture."""
import ctypes
from ctypes import wintypes
from datetime import datetime
import json
import os
import queue
import sys
import threading
import tkinter as tk
from tkinter import messagebox, ttk
from uuid import uuid4

import capture


class CaptureWindow:
    def __init__(self, root, user32):
        self.root = root
        self.user32 = user32
        self.runs = []
        self.busy = False
        self.preview_open = False
        self.results = queue.SimpleQueue()
        self.shortcuts = queue.SimpleQueue()
        self.folder = capture.STATE / "History"
        self.folder.mkdir(parents=True, exist_ok=True)
        root.title("Lab Med Capture")
        root.geometry("860x555")
        root.minsize(620, 360)
        root.protocol("WM_DELETE_WINDOW", self.close)

        outer = ttk.Frame(root, padding=14)
        outer.pack(fill="both", expand=True)
        actions = ttk.Frame(outer)
        actions.pack(fill="x", pady=(0, 12))
        self.use = ttk.Button(actions, text="Use Clipboard…", command=self.clipboard)
        self.use.pack(side="left", padx=(0, 6))
        self.copy = ttk.Button(actions, text="Copy IDs", state="disabled", command=self.copy_ids)
        self.copy.pack(side="left", padx=(0, 6))
        self.follow = ttk.Button(actions, text="Override", state="disabled", command=self.follow_up)
        self.follow.pack(side="left")
        self.hint = tk.StringVar(value="Copy text, then press Ctrl+Alt+A")
        threading.Thread(target=self.listen_for_hotkey, daemon=True).start()
        ttk.Label(actions, textvariable=self.hint).pack(side="right")

        split = ttk.Panedwindow(outer, orient="horizontal")
        split.pack(fill="both", expand=True)
        left = ttk.Frame(split)
        right = ttk.Frame(split)
        split.add(left, weight=1)
        split.add(right, weight=3)
        self.listing = tk.Listbox(left, width=29, exportselection=False, activestyle="none")
        ls = ttk.Scrollbar(left, orient="vertical", command=self.listing.yview)
        self.listing.configure(yscrollcommand=ls.set)
        ls.pack(side="right", fill="y")
        self.listing.pack(fill="both", expand=True)
        self.listing.bind("<<ListboxSelect>>", self.display)
        self.text = tk.Text(right, wrap="word", padx=12, pady=8, height=12, font="TkDefaultFont", state="disabled")
        scroll = ttk.Scrollbar(right, orient="vertical", command=self.text.yview)
        self.text.configure(yscrollcommand=scroll.set)
        scroll.pack(side="right", fill="y")
        self.text.pack(fill="both", expand=True)
        self.load()
        root.after(70, self.poll)

    def load(self):
        for path in self.folder.glob("*.json"):
            try:
                run = json.loads(path.read_text(encoding="utf-8"))
                if run["result"]["status"] == "running":
                    run["result"] = {"status": "error", "title": "Capture interrupted",
                                     "body": "The app closed before recording the result."}
                if isinstance(run["input"]["text"], str):
                    self.runs.append(run)
            except (ValueError, OSError, KeyError):
                continue
        self.runs.sort(key=lambda run: run.get("sort", 0), reverse=True)
        self.refresh()

    def selected(self):
        selected = self.listing.curselection()
        return self.runs[selected[0]] if selected else None

    def refresh(self):
        self.listing.delete(0, tk.END)
        for run in self.runs:
            preview = " ".join(run["input"]["text"].split())
            self.listing.insert(tk.END, f'{run["result"]["title"]}  •  {preview[:42]}')
        if self.runs:
            self.listing.selection_set(0)
        self.display()

    def display(self, _event=None):
        run = self.selected()
        self.copy.configure(state="disabled")
        self.follow.configure(state="disabled")
        lines = ["No runs recorded.", "", "Copy a passage and choose Use Clipboard to start."]
        if run:
            result = run["result"]
            review = result["status"] == "review"
            lines = [result["title"], run["time"], "", "Input", run["input"]["text"], ""]
            if run["input"].get("url"):
                lines += [capture.clean_url(run["input"]["url"]), ""]
            lines += ["Result", result.get("history_message", result.get("body", ""))]
            for note in result.get("history_notes", []):
                lines += ["", f'{note["disposition"]} · {note["model"]}']
                if note.get("deck"):
                    lines.append(note["deck"])
                lines.extend(f"{name}\n{value}" for name, value in note["fields"].items())
                if note.get("nid"):
                    lines.append(capture.encode_ids([note]))
            if result.get("ids"):
                self.copy.configure(state="normal")
            if not self.busy and (result.get("override") or review):
                self.follow.configure(state="normal", text="Save Draft" if review else "Override")
        self.text.configure(state="normal")
        self.text.delete("1.0", tk.END)
        self.text.insert("1.0", "\n".join(lines))
        self.text.configure(state="disabled")

    def listen_for_hotkey(self):
        if not self.user32.RegisterHotKey(None, 1, 0x4003, 0x41):
            self.shortcuts.put(False)
            return
        event = wintypes.MSG()
        while self.user32.GetMessageW(ctypes.byref(event), None, 0x0312, 0x0312) > 0:
            if event.wParam == 1:
                self.shortcuts.put(True)

    def poll(self):
        try:
            while True:
                if self.shortcuts.get_nowait():
                    self.clipboard()
                else:
                    self.hint.set("Ctrl+Alt+A is in use. Choose Use Clipboard.")
        except queue.Empty:
            pass
        try:
            while True:
                run = self.results.get_nowait()
                self.busy = False
                self.use.configure(state="normal")
                self.hint.set(run["result"]["title"])
                self.persist(run)
                self.runs[0] = run
                self.refresh()
                self.root.deiconify()
                self.root.lift()
        except queue.Empty:
            pass
        self.root.after(70, self.poll)

    def clipboard(self):
        if self.busy or self.preview_open:
            return
        self.root.deiconify()
        self.root.lift()
        try:
            text = self.root.clipboard_get()
        except tk.TclError:
            messagebox.showinfo("No clipboard text", "Copy some text before capturing.", parent=self.root)
            return
        if not text.strip():
            return
        self.preview_open = True
        dialog = tk.Toplevel(self.root)
        dialog.title("Use clipboard text?")
        dialog.geometry("540x340")
        dialog.transient(self.root)
        dialog.grab_set()
        body = tk.Text(dialog, wrap="word", height=10, padx=8, pady=8, font="TkDefaultFont")
        body.pack(fill="both", expand=True, padx=14, pady=14)
        body.insert(tk.END, text[:30_001])
        body.configure(state="disabled")
        footer = ttk.Frame(dialog, padding=(14, 0, 14, 12))
        footer.pack(fill="x")
        def dismiss():
            self.preview_open = False
            dialog.destroy()
        def submit():
            dismiss()
            self.enqueue({"text": text})
        ttk.Button(footer, text="Use Clipboard", command=submit).pack(side="right")
        ttk.Button(footer, text="Cancel", command=dismiss).pack(side="right", padx=8)
        dialog.protocol("WM_DELETE_WINDOW", dismiss)
        dialog.bind("<Escape>", lambda _event: dismiss())
        dialog.focus_set()

    def copy_ids(self):
        run = self.selected()
        if run and run["result"].get("ids"):
            self.root.clipboard_clear()
            self.root.clipboard_append(run["result"]["ids"])
            self.hint.set("Anki IDs copied")

    def follow_up(self):
        run = self.selected()
        if not run or self.busy:
            return
        data = dict(run["input"])
        result = run["result"]
        if result["status"] == "review":
            if not messagebox.askyesno("Save draft", "Save these notes to Anki?", parent=self.root):
                return
            data["approved_draft"] = result["draft"]
        else:
            data.pop("approved_draft", None)
            data.update(override=True, previous_reason=result["body"], already_saved=result.get("saved", []))
        self.enqueue(data)

    def persist(self, run):
        path = self.folder / (run["id"] + ".json")
        temporary = path.with_suffix(".tmp")
        try:
            temporary.write_text(json.dumps(run, ensure_ascii=False), encoding="utf-8")
            temporary.replace(path)
        except OSError as exc:
            messagebox.showwarning("Run history couldn’t be saved", str(exc), parent=self.root)

    def enqueue(self, data):
        self.busy = True
        self.hint.set("Capture running…")
        self.use.configure(state="disabled")
        run = {"id": str(uuid4()), "time": datetime.now().astimezone().strftime("%d %b %Y, %H:%M"),
               "sort": datetime.now().timestamp(), "input": data,
               "result": {"status": "running", "title": "Capture running", "body": ""}}
        self.persist(run)
        self.runs.insert(0, run)
        self.refresh()

        def work():
            try:
                with capture.worker_lock():
                    result = capture.execute(dict(data))
            except (capture.CaptureError, OSError, ValueError, KeyError) as exc:
                result = {"status": "error", "title": "Capture stopped", "body": str(exc)}
            self.results.put({**run, "result": result})
        threading.Thread(target=work, daemon=True).start()

    def close(self):
        if self.busy:
            self.root.iconify()
            return
        self.root.destroy()


def main():
    if os.name != "nt":
        raise SystemExit("This entry point is for Windows.")
    root = tk.Tk()
    CaptureWindow(root, ctypes.windll.user32)
    if "--smoke-test" in sys.argv:
        root.after(250, root.destroy)
    root.mainloop()


if __name__ == "__main__":
    main()
