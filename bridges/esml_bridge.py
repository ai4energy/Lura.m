#!/usr/bin/env python3
"""Ai4Energy Lura.m 零第三方依赖 ESML C-ABI 桥（Python 标准库 ctypes）。

维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）

用途：
  为不支持原生 loadlibrary/calllib 的 M 语言宿主（GNU Octave 11+、未配置 C 编译器的 MATLAB/Syslab）
  提供零外部依赖的本地 ESML 社区运行库调用后端。

请求/响应 JSON 协议（单行 stdin/stdout、--one、或 --request-file/--response-file）：
  {"op":"abi"}
  {"op":"version"} / {"op":"fluids"}
  {"op":"props_tp","prop":"h","fluid":"water","T":300.0,"p":101325.0}
  {"op":"props_tx","prop":"h","fluid":"water","T":373.15,"x":0.5}
  {"op":"check","src":"<base64>"}
  {"op":"fmt","src":"<base64>","to_xml":true}
  {"op":"run","src":"<base64>","task":"<base64>"}
  {"op":"sha256_file","path":"..."}   # 无需加载动态库即可执行（支持运行库下载校验）

库路径解析顺序：
  --lib 参数 > ESML_PUBLIC_LIB / ESML_LIB 环境变量 > <repo>/deps/ > ESML_CACHE_DIR 或 ~/.cache/esml。
"""

from __future__ import annotations

import base64
import ctypes
import hashlib
import json
import os
import pathlib
import sys

RUNTIME_FILENAME_LINUX = "libesml-3.0.1-20270102-linux-x86_64.so"
RUNTIME_FILENAME_WIN = "esml-3.0.1-20270102-windows-x86_64.dll"
LEGACY_FILENAME_LINUX = "libesml_public.so"
LEGACY_FILENAME_WIN = "esml_public.dll"


def default_libpath() -> str:
    for name in ("ESML_PUBLIC_LIB", "ESML_LIB"):
        v = os.environ.get(name, "").strip()
        if v:
            return v

    if sys.platform.startswith("win"):
        names = (RUNTIME_FILENAME_WIN, LEGACY_FILENAME_WIN)
    elif sys.platform.startswith("linux"):
        names = (RUNTIME_FILENAME_LINUX, LEGACY_FILENAME_LINUX)
    else:
        raise RuntimeError(
            "Lura:UnsupportedPlatform: 当前平台暂无预编译社区运行库，请设置 ESML_PUBLIC_LIB 或使用 remote=true。"
        )

    repo_root = pathlib.Path(__file__).resolve().parent.parent
    cache_env = os.environ.get("ESML_CACHE_DIR", "").strip()
    cache_dir = pathlib.Path(cache_env) if cache_env else (pathlib.Path.home() / ".cache" / "esml")

    for fname in names:
        for cand in (repo_root / "deps" / fname, cache_dir / fname):
            if cand.is_file():
                return str(cand)
    return str(cache_dir / names[0])


class Bridge:
    """直接经 ctypes 对接官方预编译 ESML 社区运行库（9 项 C-ABI 符号）。"""

    def __init__(self, libpath: str | None = None) -> None:
        path = libpath or default_libpath()
        if not os.path.isfile(path):
            raise FileNotFoundError(
                "ESML runtime not found at %s (run Lura.install_runtime() first)" % path
            )
        self.libpath = path
        self.lib = ctypes.CDLL(path)
        self.lib.esml_public_abi_version.argtypes = []
        self.lib.esml_public_abi_version.restype = ctypes.c_uint32
        for fn in ("esml_public_version", "esml_public_allowed_fluids"):
            f = getattr(self.lib, fn)
            f.argtypes = []
            f.restype = ctypes.c_void_p
        self.lib.esml_public_free_string.argtypes = [ctypes.c_void_p]
        self.lib.esml_public_free_string.restype = None

        p = ctypes.c_void_p
        sz = ctypes.c_size_t
        for fn, args in {
            "esml_public_check": [p, sz],
            "esml_public_fmt": [p, sz, ctypes.c_int32],
            "esml_public_run": [p, sz, p, sz],
            "esml_public_props_tp": [p, sz, p, sz, ctypes.c_double, ctypes.c_double],
            "esml_public_props_tx": [p, sz, p, sz, ctypes.c_double, ctypes.c_double],
        }.items():
            f = getattr(self.lib, fn)
            f.argtypes = args
            f.restype = ctypes.c_void_p

    def _take(self, ptr: int | None) -> str:
        if not ptr:
            return ""
        try:
            return ctypes.string_at(ptr).decode("utf-8", "replace")
        finally:
            self.lib.esml_public_free_string(ptr)

    @staticmethod
    def _buf(b: bytes):
        if not b:
            return (ctypes.c_uint8 * 1)(0), 0
        return (ctypes.c_uint8 * len(b)).from_buffer_copy(b), len(b)

    def abi(self) -> int:
        return int(self.lib.esml_public_abi_version())

    def version(self) -> str:
        return self._take(self.lib.esml_public_version())

    def fluids(self) -> str:
        return self._take(self.lib.esml_public_allowed_fluids())

    def check(self, src_b: bytes) -> str:
        buf, n = self._buf(src_b)
        return self._take(self.lib.esml_public_check(buf, n))

    def fmt(self, src_b: bytes, to_xml: bool = False) -> str:
        buf, n = self._buf(src_b)
        return self._take(self.lib.esml_public_fmt(buf, n, 1 if to_xml else 0))

    def run(self, src_b: bytes, task_b: bytes = b"") -> str:
        sb, sn = self._buf(src_b)
        tb, tn = self._buf(task_b)
        return self._take(self.lib.esml_public_run(sb, sn, tb, tn))

    def props_tp(self, prop: str, fluid: str, T: float, p: float) -> str:
        pb, pn = self._buf(prop.encode("utf-8"))
        fb, fn = self._buf(fluid.encode("utf-8"))
        return self._take(self.lib.esml_public_props_tp(pb, pn, fb, fn, float(T), float(p)))

    def props_tx(self, prop: str, fluid: str, T: float, x: float) -> str:
        pb, pn = self._buf(prop.encode("utf-8"))
        fb, fn = self._buf(fluid.encode("utf-8"))
        return self._take(self.lib.esml_public_props_tx(pb, pn, fb, fn, float(T), float(x)))


def _decode_bytes_field(req: dict, b64_key: str, text_key: str = "") -> bytes:
    if text_key and req.get(text_key) is not None:
        return str(req[text_key]).encode("utf-8")
    raw = req.get(b64_key, "")
    if not raw:
        return b""
    return base64.b64decode(raw)


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


class LazyBridgeHolder:
    """延迟加载运行库句柄，确保 sha256_file 在运行库下载校验前即可独立工作。"""

    def __init__(self, libpath: str | None = None) -> None:
        self.libpath = libpath
        self._bridge: Bridge | None = None

    def get(self) -> Bridge:
        if self._bridge is None:
            self._bridge = Bridge(self.libpath)
        return self._bridge


def handle(req: dict, holder: LazyBridgeHolder | Bridge) -> dict:
    op = req.get("op")
    if op == "sha256_file":
        return {"ok": True, "value": sha256_file(req["path"])}

    br = holder.get() if isinstance(holder, LazyBridgeHolder) else holder
    if op == "abi":
        return {"ok": True, "value": br.abi()}
    if op == "version":
        return {"ok": True, "value": br.version()}
    if op == "fluids":
        return {"ok": True, "value": br.fluids()}
    if op == "props_tp":
        return {"ok": True, "value": br.props_tp(req["prop"], req["fluid"], req["T"], req["p"])}
    if op == "props_tx":
        return {"ok": True, "value": br.props_tx(req["prop"], req["fluid"], req["T"], req["x"])}
    if op == "check":
        return {"ok": True, "value": br.check(_decode_bytes_field(req, "src", "src_text"))}
    if op == "fmt":
        return {
            "ok": True,
            "value": br.fmt(_decode_bytes_field(req, "src", "src_text"), bool(req.get("to_xml"))),
        }
    if op == "run":
        src = _decode_bytes_field(req, "src", "src_text")
        task = _decode_bytes_field(req, "task", "task_text")
        return {"ok": True, "value": br.run(src, task)}
    raise ValueError("unknown op: %r" % op)


def _run_one(holder: LazyBridgeHolder, payload_or_line) -> tuple[dict, bool]:
    try:
        req = json.loads(payload_or_line) if isinstance(payload_or_line, str) else payload_or_line
        return handle(req, holder), True
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "error": "%s: %s" % (type(e).__name__, e)}, False


def _run_self_test(libpath: str | None = None) -> int:
    holder = LazyBridgeHolder(libpath)
    br = holder.get()
    abi = br.abi()
    ver = br.version().strip()
    fluids = json.loads(br.fluids())
    assert abi == 3, f"expected abi=3, got {abi}"
    assert ver == "3.0.1", f"expected version=3.0.1, got {ver}"
    assert fluids == ["water", "air", "co2", "r134a", "nh3", "ch4"], f"unexpected fluids: {fluids}"

    h_tp = json.loads(br.props_tp("h", "water", 300.0, 101325.0))
    assert h_tp["ok"] and abs(h_tp["value"] - 112665.0434185398) < 1e-6, h_tp
    h_tx = json.loads(br.props_tx("h", "water", 373.15, 0.5))
    assert h_tx["ok"] and 1.0e6 < h_tx["value"] < 2.0e6, h_tx

    digest = sha256_file(br.libpath)
    assert len(digest) == 64

    tiny_src = (
        'esml Tiny version "3.0.1"\n\n'
        "model TinyModel {\n"
        "  param a : Real = 2.0\n"
        "  var x : Real init 1.0\n"
        "  eq e1 : x = a + 1.0\n"
        "}\n\n"
        "system S {\n  inst m : TinyModel\n}\n\n"
        "task t : steady (system=S) {\n  obs m.x\n}\n"
    ).encode("utf-8")
    chk = json.loads(br.check(tiny_src))
    assert chk["ok"] is True, chk
    fmt_xml = json.loads(br.fmt(tiny_src, to_xml=True))
    assert fmt_xml["ok"] and 'xmlns="https://www.ai4energy.cn/esml/v3"' in fmt_xml["text"], fmt_xml
    sol = json.loads(br.run(tiny_src, b""))
    assert sol["ok"] and abs(sol["observables"]["m.x"] - 3.0) < 1e-6, sol

    print(f"[PASS] esml_bridge.py self-test: lib={br.libpath}")
    print(f"       abi={abi} version={ver} fluids={fluids} sha256={digest[:16]}...")
    print(f"       props_tp(h,water,300K,1atm)={h_tp['value']} props_tx(h,water,373.15K,0.5)={h_tx['value']}")
    print(f"       run(Tiny).m.x={sol['observables']['m.x']}")
    return 0


def main() -> int:
    libpath = None
    one = None
    req_file = None
    resp_file = None
    self_test = False
    args = sys.argv[1:]
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--lib" and i + 1 < len(args):
            libpath = args[i + 1]
            i += 2
        elif a == "--one" and i + 1 < len(args):
            one = args[i + 1]
            i += 2
        elif a == "--request-file" and i + 1 < len(args):
            req_file = args[i + 1]
            i += 2
        elif a == "--response-file" and i + 1 < len(args):
            resp_file = args[i + 1]
            i += 2
        elif a == "--self-test":
            self_test = True
            i += 1
        else:
            i += 1

    if self_test:
        try:
            return _run_self_test(libpath)
        except Exception as e:  # noqa: BLE001
            sys.stdout.write(json.dumps({"ok": False, "error": "%s: %s" % (type(e).__name__, e)}, ensure_ascii=False) + "\n")
            return 1

    holder = LazyBridgeHolder(libpath)

    if one is not None:
        out, ok = _run_one(holder, one)
        sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
        sys.stdout.flush()
        return 0 if ok else 1

    if req_file and resp_file:
        try:
            with open(req_file, "r", encoding="utf-8") as fh:
                req = json.load(fh)
            out, ok = _run_one(holder, req)
        except Exception as e:  # noqa: BLE001
            out, ok = {"ok": False, "error": "%s: %s" % (type(e).__name__, e)}, False
        with open(resp_file, "w", encoding="utf-8") as fh:
            json.dump(out, fh, ensure_ascii=False)
        return 0 if ok else 1

    had_lines = False
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        had_lines = True
        out, _ = _run_one(holder, line)
        sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
        sys.stdout.flush()

    if not had_lines and not sys.stdin.isatty():
        # 直接执行 `python3 bridges/esml_bridge.py` 且无 stdin 输入时执行自检，方便 CI/人工一键验证
        return _run_self_test(libpath)
    return 0


if __name__ == "__main__":
    sys.exit(main())
