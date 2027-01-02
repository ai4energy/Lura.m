#!/usr/bin/env python3
"""Ai4Energy Lura.m MATLAB 接口静态完整性、C-ABI 对齐、13 层语法、跨语言一致项与许可合规自动核验脚本。

维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）

支持直接执行（`python3 tests/verify_luram_static_and_api.py`）与 `pytest` 自动化测试。
"""

from __future__ import annotations

import base64
import ctypes
import hashlib
import json
import math
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from typing import Any, Optional

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
LURA_M = REPO_ROOT / "Lura.m"
HEADER_H = REPO_ROOT / "include" / "esml_public.h"
PYTHON_BRIDGE = REPO_ROOT / "bridges" / "esml_bridge.py"
JULIA_BRIDGE = REPO_ROOT / "bridges" / "EsmlBridge.jl"
JULIA_BRIDGE_TEST = REPO_ROOT / "tests" / "probe" / "bridge_test.jl"
PROBE_DIR = REPO_ROOT / "tests" / "probe"
RUNTIME_FILENAME_LINUX = "libesml-3.0.1-20270102-linux-x86_64.so"
RUNTIME_FILENAME_WIN = "esml-3.0.1-20270102-windows-x86_64.dll"
RUNTIME_SHA256_LINUX = "c6cf3c04db3ba6052f267d02596720ff2e9ebe8c8e46f0c5a9a72b4b3d4f7e33"
RUNTIME_SHA256_WIN = "46f88bb30874206f358261668152b86a2c918cd0042a65b2c3532141acbb6741"
OFFICIAL_ATTRIBUTION = "Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）"
ESML_V3_NS = "https://www.ai4energy.cn/esml/v3"

EXPECTED_13_SPEC_STEMS = [
    "01_D_skeleton",
    "02_L0_type_unit",
    "03_L1_expr_equation",
    "04_L2_discrete_bounds",
    "05_L3_model_optimize",
    "06_L4_port_component",
    "07_L5_instance_system",
    "08_L6_connect_flowsheet",
    "09_L7_partition_multi_unit",
    "10_L8_function_props",
    "11_L9_method_schedule",
    "12_T_tasks_multi",
    "13_X_use_roundtrip",
]

EXPECTED_CONSTANT_PROPERTIES = {
    "Version",
    "EsmlSpecVersion",
    "RuntimeVersion",
    "RuntimeDate",
    "EsmlXmlNamespace",
}

EXPECTED_PROPERTIES = {
    "Name",
    "Remote",
    "Host",
    "ApiKey",
    "Timeout",
    "TimeSpan",
    "TimeUnit",
    "Params",
    "Vars",
    "Eqs",
    "ObjSense",
    "ObjExpr",
    "Tasks",
}

EXPECTED_INSTANCE_METHODS = {
    "Lura",
    "Param",
    "Var",
    "Equation",
    "Equations",
    "Minimize",
    "Maximize",
    "set_tspan",
    "Task",
    "summary",
    "to_esml",
    "check",
    "to_xml",
    "to_esmlx",
    "solve",
}

EXPECTED_PRIVATE_INSTANCE_METHODS = {
    "assert_unique_symbol",
    "infer_mode",
    "is_decision_var",
    "match_opt_state_vars",
}

EXPECTED_STATIC_PUBLIC_METHODS = {
    "resolve_host",
    "resolve_backend",
    "abi_json",
    "ensure_lib",
    "unload_lib",
    "abi_version",
    "engine_version",
    "allowed_fluids",
    "runtime_filename",
    "esml_distribution_bases",
    "runtime_cache_dir",
    "install_runtime",
    "check_esml",
    "fmt_esml",
    "run_local",
    "props",
    "props_tx",
    "props_expr",
    "run_remote",
    "library_fetch",
    "library_search",
    "library_from_document",
    "library_load",
    "library_to_esml",
    "library_to_xml",
    "library_to_esmlx",
    "library_check",
    "library_run",
    "verify_runtime_sha256",
    "resolve_lib_path",
    "sha256_file",
    "library_default_cache_base",
    "library_collect_entries",
    "run_esml",
    "normalize_unit",
    "infer_type",
    "fmt_unit",
    "sanitize_ident",
    "strip_obs_key",
}

EXPECTED_STATIC_PRIVATE_METHODS = {
    "validate_symbol_name",
    "validate_time_unit",
    "bound_ident",
    "kuhn_augment",
    "default_platform_sha256",
    "is_mac",
    "is_octave",
    "has_matlab_ffi",
    "has_syslab_bridge",
    "abi_call_matlab",
    "ensure_syslab_bridge",
    "decode_syslab_bytes",
    "abi_call_syslab",
    "resolve_python_executable",
    "abi_call_python",
    "user_home_dir",
    "is_hex_sha256",
    "str_contains",
    "str_splitlines",
    "to_json",
    "json_encode_value",
    "json_escape_str",
    "read_url_text",
    "assert_web_http_available",
    "download_file",
    "shell_quote",
    "make_valid_name",
    "base64_encode_bytes",
    "utf8_raw_bytes",
    "utf8_decode",
    "read_utf8_file",
    "write_utf8_file",
    "safe_delete",
    "utf8_bytes",
    "take_c_string",
    "normalize_fluid_name",
    "normalize_prop_name",
    "fluid_domain",
    "extract_fluids_from_source",
    "normalize_solution",
    "build_clean_field_struct",
    "submit_remote_payload",
    "extract_tar_gz",
}


# ---------------------------------------------------------------------------
# MATLAB 词法与结构静态解析工具
# ---------------------------------------------------------------------------

BLOCK_OPENERS = {
    "classdef",
    "properties",
    "methods",
    "events",
    "enumeration",
    "function",
    "if",
    "for",
    "parfor",
    "while",
    "switch",
    "try",
    "spmd",
}


def strip_matlab_comments_and_strings(source: str) -> str:
    """精确剥离 MATLAB 注释与字符串字面量，正确区分字符字面量引号与矩阵转置引号。"""
    out: list[str] = []
    lines = source.splitlines()
    in_block_comment = False
    for raw_line in lines:
        stripped = raw_line.strip()
        if in_block_comment:
            if stripped == "%}":
                in_block_comment = False
            out.append("")
            continue
        if stripped == "%{":
            in_block_comment = True
            out.append("")
            continue

        buf: list[str] = []
        i = 0
        n = len(raw_line)
        prev_was_transpose = False
        while i < n:
            ch = raw_line[i]
            if ch == "%":
                break
            if ch == '"':
                buf.append(" ")
                i += 1
                while i < n:
                    if raw_line[i] == '"':
                        if i + 1 < n and raw_line[i + 1] == '"':
                            i += 2
                            continue
                        i += 1
                        break
                    i += 1
                prev_was_transpose = False
                continue
            if ch == "'":
                prev_ch = raw_line[i - 1] if i > 0 else ""
                is_transpose = (
                    (bool(prev_ch) and (prev_ch.isalnum() or prev_ch in "_)]}."))
                    or prev_was_transpose
                )
                if is_transpose:
                    buf.append(" ")
                    i += 1
                    prev_was_transpose = True
                    continue
                buf.append(" ")
                i += 1
                while i < n:
                    if raw_line[i] == "'":
                        if i + 1 < n and raw_line[i + 1] == "'":
                            i += 2
                            continue
                        i += 1
                        break
                    i += 1
                prev_was_transpose = False
                continue
            if raw_line[i : i + 3] == "...":
                break
            buf.append(ch)
            prev_was_transpose = False
            i += 1
        out.append("".join(buf))
    assert not in_block_comment, "存在未闭合的 MATLAB 块注释 %{ ... %}"
    return "\n".join(out)


def check_matlab_balance(path: pathlib.Path) -> dict[str, Any]:
    """校验单个 .m 文件的括号平衡与代码块开闭（end）配对平衡。"""
    src = path.read_text(encoding="utf-8")
    cleaned = strip_matlab_comments_and_strings(src)

    pair_map = {")": "(", "]": "[", "}": "{"}
    delim_stack: list[tuple[str, int]] = []
    for lineno, line in enumerate(cleaned.splitlines(), 1):
        for ch in line:
            if ch in "([{":
                delim_stack.append((ch, lineno))
            elif ch in ")]}":
                if not delim_stack or delim_stack[-1][0] != pair_map[ch]:
                    raise AssertionError(f"{path}:{lineno}: 括号不匹配，遇到 '{ch}'，栈顶={delim_stack[-1:]}")
                delim_stack.pop()
    if delim_stack:
        raise AssertionError(f"{path}: 存在未闭合括号 {delim_stack}")

    block_stack: list[tuple[str, int]] = []
    paren_depth = 0
    brace_depth = 0
    token_re = re.compile(r"[A-Za-z_][A-Za-z0-9_]*|[(){}\[\];,.]")
    for lineno, line in enumerate(cleaned.splitlines(), 1):
        tokens = list(token_re.finditer(line))
        for idx, m in enumerate(tokens):
            tok = m.group(0)
            if tok == "(":
                paren_depth += 1
                continue
            if tok == ")":
                paren_depth = max(0, paren_depth - 1)
                continue
            if tok == "{":
                brace_depth += 1
                continue
            if tok == "}":
                brace_depth = max(0, brace_depth - 1)
                continue

            if paren_depth > 0 or brace_depth > 0:
                continue

            prev_tok = tokens[idx - 1].group(0) if idx > 0 else ""
            if prev_tok == ".":
                continue

            if tok in BLOCK_OPENERS and (idx == 0 or prev_tok in (";", ",")):
                block_stack.append((tok, lineno))
            elif tok == "end":
                if not block_stack:
                    raise AssertionError(f"{path}:{lineno}: 多余的 'end'，当前块栈为空")
                block_stack.pop()

    if block_stack:
        raise AssertionError(f"{path}: 存在未闭合的代码块 {block_stack}")

    return {"file": str(path.relative_to(REPO_ROOT)), "lines": len(src.splitlines()), "ok": True}


def parse_lura_class_structure(path: pathlib.Path) -> dict[str, Any]:
    """解析 Lura.m 的常量属性表、实例属性表、各访问级别方法集合及方法体文本。"""
    src = path.read_text(encoding="utf-8")
    lines = src.splitlines()
    props: set[str] = set()
    const_props: dict[str, str] = {}
    sections: dict[str, set[str]] = {
        "instance_public": set(),
        "instance_private": set(),
        "static_public": set(),
        "static_private": set(),
    }
    method_bodies: dict[str, str] = {}

    cur_section: Optional[str] = None
    in_props_mode: Optional[str] = None
    cur_func: Optional[str] = None
    cur_func_lines: list[str] = []
    func_depth = 0

    func_re = re.compile(
        r"^\s*function\s+(?:(?:\[[^\]]+\]|[A-Za-z_][A-Za-z0-9_]*)\s*=\s*)?([A-Za-z_][A-Za-z0-9_]*)\s*\("
    )
    prop_re = re.compile(r"^\s{8}([A-Za-z_][A-Za-z0-9_]*)\b")
    const_val_re = re.compile(r"^\s{8}([A-Za-z_][A-Za-z0-9_]*)\s*(?:char\s*)?=\s*'([^']*)'")

    for line in lines:
        s = line.strip()
        if cur_func is not None:
            cur_func_lines.append(line)
            cleaned_line = strip_matlab_comments_and_strings(line)
            tokens = re.findall(r"[A-Za-z_][A-Za-z0-9_]*|[(){}]", cleaned_line)
            p_d = 0
            b_d = 0
            for ti, tk in enumerate(tokens):
                if tk == "(":
                    p_d += 1
                elif tk == ")":
                    p_d = max(0, p_d - 1)
                elif tk == "{":
                    b_d += 1
                elif tk == "}":
                    b_d = max(0, b_d - 1)
                elif p_d == 0 and b_d == 0:
                    prev_t = tokens[ti - 1] if ti > 0 else ""
                    if prev_t != "." and tk in {"if", "for", "parfor", "while", "switch", "try", "spmd"}:
                        func_depth += 1
                    elif prev_t != "." and tk == "end":
                        func_depth -= 1
            if func_depth == 0:
                method_bodies[cur_func] = "\n".join(cur_func_lines)
                cur_func = None
                cur_func_lines = []
            continue

        if s.startswith("properties"):
            in_props_mode = "constant" if "Constant" in s else "instance"
            cur_section = None
            continue
        if in_props_mode is not None:
            if s == "end":
                in_props_mode = None
                continue
            if in_props_mode == "constant":
                mc = const_val_re.match(line)
                if mc:
                    const_props[mc.group(1)] = mc.group(2)
            else:
                mp = prop_re.match(line)
                if mp:
                    props.add(mp.group(1))
            continue

        if s.startswith("methods"):
            if "Static" in s and "private" in s:
                cur_section = "static_private"
            elif "Static" in s:
                cur_section = "static_public"
            elif "private" in s:
                cur_section = "instance_private"
            else:
                cur_section = "instance_public"
            continue

        mf = func_re.match(line)
        if mf and cur_section is not None:
            fname = mf.group(1)
            sections[cur_section].add(fname)
            cur_func = fname
            cur_func_lines = [line]
            func_depth = 1

    return {
        "constant_properties": const_props,
        "properties": props,
        "sections": sections,
        "method_bodies": method_bodies,
    }


def parse_infer_type_table(lura_src: str) -> dict[str, str]:
    """直接从 Lura.m 的 infer_type 方法中提取全部单位 -> ESML 物理类型映射。"""
    m = re.search(r"function\s+ty\s*=\s*infer_type\(u\)(.*?)^\s{8}end\b", lura_src, re.S | re.M)
    assert m, "未在 Lura.m 中找到 infer_type(u) 定义"
    body = m.group(1)
    mapping: dict[str, str] = {}
    for cm in re.finditer(r"case\s*\{([^}]+)\}\s*\n\s*ty\s*=\s*'([^']+)'", body):
        units = re.findall(r"'([^']+)'", cm.group(1))
        ty = cm.group(2)
        for u in units:
            mapping[u] = ty
    return mapping


# ---------------------------------------------------------------------------
# 本地 libesml C-ABI 真实封装与 Lura.m 代码生成镜像（用于端到端实跑校验）
# ---------------------------------------------------------------------------

def _platform_runtime_spec(platform_name: Optional[str] = None) -> tuple[str, str]:
    """按 sys.platform 返回当前平台对应的 (官方运行库文件名, 官方钉死 SHA-256)。"""
    plat = (platform_name if platform_name is not None else sys.platform).lower()
    if plat.startswith("win"):
        return RUNTIME_FILENAME_WIN, RUNTIME_SHA256_WIN
    if plat.startswith("linux"):
        return RUNTIME_FILENAME_LINUX, RUNTIME_SHA256_LINUX
    raise AssertionError(
        f"当前平台 {plat} 暂无预编译社区运行库（官方支持 Linux x86_64 与 Windows x86_64）"
    )


def _candidate_runtime_paths(platform_name: Optional[str] = None) -> list[pathlib.Path]:
    """构造按优先级排序的运行库候选路径（同时覆盖 ESML_PUBLIC_LIB/ESML_LIB、deps/、ESML_CACHE_DIR 与 ~/.cache/esml/）。"""
    runtime_filename, _ = _platform_runtime_spec(platform_name)
    cands: list[pathlib.Path] = []
    for env_key in ("ESML_PUBLIC_LIB", "ESML_LIB"):
        ev = os.environ.get(env_key, "").strip()
        if ev:
            cands.append(pathlib.Path(ev))
    cands.append(REPO_ROOT / "deps" / runtime_filename)
    cache_env = os.environ.get("ESML_CACHE_DIR", "").strip()
    if cache_env:
        cands.append(pathlib.Path(cache_env) / runtime_filename)
    cands.append(pathlib.Path.home() / ".cache" / "esml" / runtime_filename)
    for sib in (
        REPO_ROOT.parent / "Lura.jl" / "deps" / runtime_filename,
        REPO_ROOT.parent / "pylura" / "src" / "esml" / "_native" / runtime_filename,
        REPO_ROOT.parent / "w2-lurajl-p0" / "deps" / runtime_filename,
        REPO_ROOT.parent / "w2-pylura-p0" / "src" / "esml" / "_native" / runtime_filename,
    ):
        cands.append(sib)
    return cands


def _resolve_runtime_path() -> pathlib.Path:
    """按 sys.platform 自动选择 Linux .so 或 Windows .dll，并在 ESML_PUBLIC_LIB / deps/ / ~/.cache/esml/ 中查找。"""
    runtime_filename, _ = _platform_runtime_spec()
    cands = _candidate_runtime_paths()
    for p in cands:
        if p.is_file():
            return p
    raise AssertionError(
        f"未找到当前平台社区运行库 {runtime_filename}（已检查 ESML_PUBLIC_LIB、deps/、ESML_CACHE_DIR、~/.cache/esml/；"
        "请先执行 Lura.install_runtime() 或设置 ESML_PUBLIC_LIB）"
    )


_resolve_runtime_so_path = _resolve_runtime_path


class NativeLibEsml:
    """直接加载当前平台本地社区运行库（Linux .so / Windows .dll）执行真实验算。"""

    def __init__(self, so_path: pathlib.Path) -> None:
        self.so_path = so_path
        lib = ctypes.CDLL(str(so_path))
        lib.esml_public_abi_version.argtypes = []
        lib.esml_public_abi_version.restype = ctypes.c_uint32
        lib.esml_public_version.argtypes = []
        lib.esml_public_version.restype = ctypes.c_void_p
        lib.esml_public_allowed_fluids.argtypes = []
        lib.esml_public_allowed_fluids.restype = ctypes.c_void_p
        lib.esml_public_free_string.argtypes = [ctypes.c_void_p]
        lib.esml_public_free_string.restype = None
        lib.esml_public_check.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
        lib.esml_public_check.restype = ctypes.c_void_p
        lib.esml_public_fmt.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_int]
        lib.esml_public_fmt.restype = ctypes.c_void_p
        lib.esml_public_run.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_size_t]
        lib.esml_public_run.restype = ctypes.c_void_p
        lib.esml_public_props_tp.argtypes = [
            ctypes.c_char_p,
            ctypes.c_size_t,
            ctypes.c_char_p,
            ctypes.c_size_t,
            ctypes.c_double,
            ctypes.c_double,
        ]
        lib.esml_public_props_tp.restype = ctypes.c_void_p
        lib.esml_public_props_tx.argtypes = [
            ctypes.c_char_p,
            ctypes.c_size_t,
            ctypes.c_char_p,
            ctypes.c_size_t,
            ctypes.c_double,
            ctypes.c_double,
        ]
        lib.esml_public_props_tx.restype = ctypes.c_void_p
        self._lib = lib

    def _take(self, ptr: int) -> str:
        if not ptr:
            return ""
        try:
            return ctypes.string_at(ptr).decode("utf-8")
        finally:
            self._lib.esml_public_free_string(ptr)

    def abi_version(self) -> int:
        return int(self._lib.esml_public_abi_version())

    def engine_version(self) -> str:
        return self._take(self._lib.esml_public_version()).strip()

    def allowed_fluids(self) -> list[str]:
        return list(json.loads(self._take(self._lib.esml_public_allowed_fluids())))

    def check(self, src: str) -> dict[str, Any]:
        b = src.encode("utf-8")
        return json.loads(self._take(self._lib.esml_public_check(b, len(b))))

    def fmt(self, src: str, to_xml: bool = False) -> dict[str, Any]:
        b = src.encode("utf-8")
        return json.loads(self._take(self._lib.esml_public_fmt(b, len(b), 1 if to_xml else 0)))

    def run(self, src: str, task: str = "") -> dict[str, Any]:
        sb = src.encode("utf-8")
        tb = task.encode("utf-8")
        return json.loads(self._take(self._lib.esml_public_run(sb, len(sb), tb, len(tb))))

    def props_tp(self, prop: str, fluid: str, T: float, p: float) -> dict[str, Any]:
        pb, fb = prop.encode("utf-8"), fluid.encode("utf-8")
        return json.loads(self._take(self._lib.esml_public_props_tp(pb, len(pb), fb, len(fb), float(T), float(p))))

    def props_tx(self, prop: str, fluid: str, T: float, x: float) -> dict[str, Any]:
        pb, fb = prop.encode("utf-8"), fluid.encode("utf-8")
        return json.loads(self._take(self._lib.esml_public_props_tx(pb, len(pb), fb, len(fb), float(T), float(x))))


def matlab_valid_field(key: str) -> str:
    """模拟 MATLAB jsondecode 对 JSON 键的字段名合法化规则（matlab.lang.makeValidName）。"""
    out = re.sub(r"[^A-Za-z0-9_]", "_", key)
    out = re.sub(r"_+", "_", out)
    if out and out[0].isdigit():
        out = "x" + out
    return out


def strip_obs_key(raw_key: str) -> str:
    """与 Lura.strip_obs_key 等价的键名清洗规则。"""
    s = re.sub(r"\s*\[[^\]]*\]\s*$", "", raw_key.strip())
    s = re.sub(r"^m\.", "", s)
    return s.strip()


def normalize_unit_mirror(raw: str) -> str:
    u = raw.strip()
    aliases = {
        "°C": "degC",
        "℃": "degC",
        "C": "degC",
        "degc": "degC",
        "celsius": "degC",
        "m3": "m^3",
        "kg/m3": "kg/m^3",
        "g/cm3": "g/cm^3",
        "sec": "s",
        "secs": "s",
        "second": "s",
        "seconds": "s",
        "mins": "min",
        "minute": "min",
        "minutes": "min",
        "hr": "h",
        "hrs": "h",
        "hour": "h",
        "hours": "h",
        "day": "d",
        "days": "d",
    }
    return aliases.get(u, u)


def bound_ident_mirror(prefix: str, var_name: str) -> str:
    tail = var_name.lstrip("_") or "v"
    return re.sub(r"_+", "_", f"{prefix}_{tail}")


@dataclass
class LuraMatlabMirror:
    """与 Lura.m 的 to_esml() / match_opt_state_vars() / normalize_solution() 逐行等价的 Python 镜像。"""

    name: str
    unit_map: dict[str, str]
    time_span: list[float] = field(default_factory=list)
    time_unit: str = "s"
    params: list[tuple[str, float, str]] = field(default_factory=list)
    vars: list[dict[str, Any]] = field(default_factory=list)
    eqs: list[str] = field(default_factory=list)
    obj_sense: str = ""
    obj_expr: str = ""
    tasks: list[dict[str, Any]] = field(default_factory=list)

    def Param(self, name: str, val: float, unit: str = "") -> None:
        self.params.append((name, float(val), normalize_unit_mirror(unit)))

    def Var(
        self,
        name: str,
        init: float = 0.0,
        *,
        lb: float = math.nan,
        ub: float = math.nan,
        unit: str = "",
        decision: float = math.nan,
    ) -> None:
        self.vars.append(
            {
                "name": name,
                "init": float(init),
                "lb": lb,
                "ub": ub,
                "unit": normalize_unit_mirror(unit),
                "decision": decision,
            }
        )

    def Equation(self, expr: str) -> None:
        self.eqs.append(expr.strip())

    def Equations(self, exprs: list[str]) -> None:
        for e in exprs:
            self.Equation(e)

    def Minimize(self, expr: str) -> None:
        self.obj_sense = "min"
        self.obj_expr = expr.strip()

    def set_tspan(self, t0: float, t1: float, time_unit: str = "s") -> None:
        assert t1 > t0
        self.time_span = [float(t0), float(t1)]
        self.time_unit = normalize_unit_mirror(time_unit)

    def Task(
        self,
        name: str,
        kind: str = "steady",
        tspan: Optional[list[float]] = None,
        *,
        time_unit: Optional[str] = None,
        obs: Optional[list[str]] = None,
        select: str = "",
        solver: str = "",
    ) -> None:
        self.tasks.append(
            {
                "name": name,
                "kind": kind,
                "tspan": list(tspan or []),
                "time_unit": normalize_unit_mirror(time_unit or self.time_unit),
                "obs": list(obs or []),
                "select": select,
                "solver": solver,
            }
        )

    def infer_mode(self) -> str:
        if self.obj_sense:
            return "optimize"
        if len(self.time_span) == 2 or any("der(" in e for e in self.eqs):
            return "simulate"
        return "steady"

    def infer_type(self, u: str) -> str:
        return self.unit_map.get(normalize_unit_mirror(u), "Real")

    @staticmethod
    def fmt_unit(u: str) -> str:
        nu = normalize_unit_mirror(u)
        return f" [{nu}]" if nu else ""

    def match_opt_state_vars(self) -> tuple[list[bool], list[bool]]:
        n_vars = len(self.vars)
        n_eqs = len(self.eqs)
        state_mask = [False] * n_vars
        matched_eq_mask = [False] * n_eqs
        if n_vars <= 1 or n_eqs == 0:
            return state_mask, matched_eq_mask

        var_names = [v["name"] for v in self.vars]
        has_explicit = any(not math.isnan(v["decision"]) for v in self.vars)
        explicit_state = [math.isnan(v["decision"]) or v["decision"] == 0 for v in self.vars] if has_explicit else []
        if has_explicit:
            state_mask = list(explicit_state)

        eq_indices: list[int] = []
        adj: dict[int, list[int]] = {}
        for ei, eq_s in enumerate(self.eqs):
            if ("=" not in eq_s) or any(op in eq_s for op in ("<=", ">=", "!=", "==", "<", ">")):
                continue
            toks = re.findall(r"\b[A-Za-z_][A-Za-z0-9_]*\b", eq_s)
            cands: list[int] = []
            for tk in toks:
                if tk in var_names:
                    vi = var_names.index(tk)
                    if vi not in cands and (not has_explicit or explicit_state[vi]):
                        cands.append(vi)
            if not cands:
                continue

            parts = eq_s.split("=")
            explicit_lhs = ""
            explicit_rhs = ""
            if len(parts) == 2:
                lt, rt = parts[0].strip(), parts[1].strip()
                if lt in var_names:
                    lv = self.vars[var_names.index(lt)]
                    if math.isnan(lv["lb"]) and math.isnan(lv["ub"]):
                        explicit_lhs = lt
                if rt in var_names:
                    rv = self.vars[var_names.index(rt)]
                    if math.isnan(rv["lb"]) and math.isnan(rv["ub"]):
                        explicit_rhs = rt

            def _prio(vi: int) -> tuple[int, float, int]:
                vr = self.vars[vi]
                if vr["name"] in (explicit_lhs, explicit_rhs):
                    return (0, 0.0, vi)
                if math.isnan(vr["lb"]) and math.isnan(vr["ub"]):
                    return (1, 0.0, vi)
                span_key = -(vr["ub"] - vr["lb"]) if (not math.isnan(vr["lb"]) and not math.isnan(vr["ub"])) else -math.inf
                return (2, span_key, -vi)

            cands.sort(key=_prio)
            adj[ei] = cands
            eq_indices.append(ei)

        if not eq_indices:
            return state_mask, matched_eq_mask

        eq_indices.sort(key=lambda ei: (len(adj[ei]), ei))
        match_var_to_eq: dict[int, int] = {}

        def _augment(ei: int, visited: set[int]) -> bool:
            for vi in adj[ei]:
                if vi in visited:
                    continue
                visited.add(vi)
                if vi not in match_var_to_eq or _augment(match_var_to_eq[vi], visited):
                    match_var_to_eq[vi] = ei
                    return True
            return False

        max_state = sum(explicit_state) if has_explicit else (n_vars - 1)
        for ei in eq_indices:
            if len(match_var_to_eq) >= max_state:
                break
            _augment(ei, set())

        for vi, ei in match_var_to_eq.items():
            if not has_explicit:
                state_mask[vi] = True
            matched_eq_mask[ei] = True
        return state_mask, matched_eq_mask

    def to_esml(self) -> str:
        mode = self.infer_mode()
        any_opt = (mode == "optimize") or any(tk["kind"] == "optimize" for tk in self.tasks)
        state_mask, matched_eq_mask = self.match_opt_state_vars() if any_opt else ([False] * len(self.vars), [False] * len(self.eqs))

        ident = re.sub(r"_+", "_", re.sub(r"[^A-Za-z0-9_]", "_", self.name.strip())) or "LuraModel"
        if ident[0].isdigit():
            ident = "m_" + ident
        model_name = f"{ident}Model"
        lines = [f'esml {ident} version "3.0.1"', "", f"model {model_name} {{"]
        for nm, val, u in self.params:
            ty = self.infer_type(u)
            lines.append(f"  param {nm} : {ty}{self.fmt_unit(u)} = {val:.15g}")
        for idx_v, vr in enumerate(self.vars):
            ty = self.infer_type(vr["unit"])
            u_str = self.fmt_unit(vr["unit"])
            is_opt_state = any_opt and state_mask[idx_v]
            is_affine = vr["unit"] in {"degC", "Pag", "kPag", "MPag", "barg"}
            if vr["unit"] and ty != "Real":
                if not math.isnan(vr["lb"]):
                    p_lb = bound_ident_mirror("_lb_val", vr["name"])
                    lines.append(f"  param {p_lb} : {ty}{u_str} = {vr['lb']:.15g}")
                    if is_opt_state and is_affine:
                        p_lbz = bound_ident_mirror("_lb_zero", vr["name"])
                        if vr["unit"] == "degC":
                            lines.append(f"  param {p_lbz} : TemperatureDifference [deltaK] = 0.0")
                        else:
                            lines.append(f"  param {p_lbz} : Pressure [Pa] = 0.0")
                if not math.isnan(vr["ub"]):
                    p_ub = bound_ident_mirror("_ub_val", vr["name"])
                    lines.append(f"  param {p_ub} : {ty}{u_str} = {vr['ub']:.15g}")
                    if is_opt_state and is_affine:
                        p_ubz = bound_ident_mirror("_ub_zero", vr["name"])
                        if vr["unit"] == "degC":
                            lines.append(f"  param {p_ubz} : TemperatureDifference [deltaK] = 0.0")
                        else:
                            lines.append(f"  param {p_ubz} : Pressure [Pa] = 0.0")
        for idx_v, vr in enumerate(self.vars):
            ty = self.infer_type(vr["unit"])
            u_str = self.fmt_unit(vr["unit"])
            prefix = "decision var" if (any_opt and not state_mask[idx_v]) else "var"
            lines.append(f"  {prefix} {vr['name']} : {ty}{u_str} init {vr['init']:.15g}")
        for idx_v, vr in enumerate(self.vars):
            ty = self.infer_type(vr["unit"])
            has_typed = bool(vr["unit"]) and ty != "Real"
            is_opt_state = any_opt and state_mask[idx_v]
            is_affine = vr["unit"] in {"degC", "Pag", "kPag", "MPag", "barg"}
            if not math.isnan(vr["lb"]):
                con_lb = bound_ident_mirror("_lb", vr["name"])
                if has_typed:
                    p_lb = bound_ident_mirror("_lb_val", vr["name"])
                    if is_opt_state and is_affine:
                        p_lbz = bound_ident_mirror("_lb_zero", vr["name"])
                        lines.append(f"  con {con_lb} : ({vr['name']} - {p_lb}) >= {p_lbz}")
                    elif is_opt_state:
                        lines.append(f"  con {con_lb} : (1.0 * {vr['name']}) >= {p_lb}")
                    else:
                        lines.append(f"  con {con_lb} : {vr['name']} >= {p_lb}")
                else:
                    if is_opt_state:
                        lines.append(f"  con {con_lb} : ({vr['name']} - ({vr['lb']:.15g})) >= 0.0")
                    else:
                        lines.append(f"  con {con_lb} : {vr['name']} >= {vr['lb']:.15g}")
            if not math.isnan(vr["ub"]):
                con_ub = bound_ident_mirror("_ub", vr["name"])
                if has_typed:
                    p_ub = bound_ident_mirror("_ub_val", vr["name"])
                    if is_opt_state and is_affine:
                        p_ubz = bound_ident_mirror("_ub_zero", vr["name"])
                        lines.append(f"  con {con_ub} : ({vr['name']} - {p_ub}) <= {p_ubz}")
                    elif is_opt_state:
                        lines.append(f"  con {con_ub} : (1.0 * {vr['name']}) <= {p_ub}")
                    else:
                        lines.append(f"  con {con_ub} : {vr['name']} <= {p_ub}")
                else:
                    if is_opt_state:
                        lines.append(f"  con {con_ub} : ({vr['name']} - ({vr['ub']:.15g})) <= 0.0")
                    else:
                        lines.append(f"  con {con_ub} : {vr['name']} <= {vr['ub']:.15g}")
        for idx_e, eq_s in enumerate(self.eqs):
            if any(op in eq_s for op in ("<=", ">=", "!=", "<", ">")):
                kw = "con"
            elif any_opt and not matched_eq_mask[idx_e]:
                kw = "con"
            else:
                kw = "eq"
            lines.append(f"  {kw} e{idx_e + 1} : {eq_s}")
        if self.obj_sense:
            lines.append("  var obj_expr_1 : Real init 0.0")
            lines.append(f"  eq eq_obj_expr_1 : obj_expr_1 = {self.obj_expr}")
            lines.append(f"  obj {self.obj_sense} obj1 : obj_expr_1")
        lines.extend(["}", "", "system S {", f"  inst m : {model_name}", "}", ""])
        lines.append(f"task lura_{mode} : {mode} (system=S) {{")
        if mode == "simulate" and len(self.time_span) == 2:
            lines.append(f"  tspan {self.time_span[0]:.15g} {self.time_unit} .. {self.time_span[1]:.15g} {self.time_unit}")
        if self.obj_sense:
            lines.append("  select m.obj1")
        for vr in self.vars:
            lines.append(f"  obs m.{vr['name']}{self.fmt_unit(vr['unit'])}")
        lines.append("}")
        for tk in self.tasks:
            lines.append("")
            lines.append(f"task {tk['name']} : {tk['kind']} (system=S) {{")
            if len(tk["tspan"]) == 2:
                lines.append(f"  tspan {tk['tspan'][0]:.15g} {tk['time_unit']} .. {tk['tspan'][1]:.15g} {tk['time_unit']}")
            if tk["solver"]:
                lines.append(f"  solver {tk['solver']}")
            if tk["select"]:
                lines.append(f"  select {tk['select']}")
            elif tk["kind"] == "optimize" and self.obj_sense:
                lines.append("  select m.obj1")
            obs_filter = set(tk["obs"])
            for vr in self.vars:
                if obs_filter and (vr["name"] not in obs_filter and f"m.{vr['name']}" not in obs_filter):
                    continue
                lines.append(f"  obs m.{vr['name']}{self.fmt_unit(vr['unit'])}")
            lines.append("}")
        return "\n".join(lines)


def _get_native_runtime() -> NativeLibEsml:
    return NativeLibEsml(_resolve_runtime_so_path())


# ---------------------------------------------------------------------------
# 8 大核心验收测试（同时兼容 pytest 与脚本直跑）
# ---------------------------------------------------------------------------

def test_01_matlab_static_syntax_and_blocks() -> None:
    """校验 Lura.m、全部 17 个示例 .m 与 tests/probe/*.m 的括号平衡、代码块 end 配对及 addpath/方法调用合法性。"""
    m_files = [LURA_M] + sorted((REPO_ROOT / "examples").rglob("*.m"))
    assert len(m_files) == 18, f"预期 18 个 .m 文件（Lura.m + 4 个基础示例 + 13 层规范示例），实得 {len(m_files)}"

    probe_m_files = sorted(PROBE_DIR.glob("*.m"), key=lambda p: p.name)
    assert [p.name for p in probe_m_files] == ["ProbeClass.m", "mworks_probe.m"], (
        f"tests/probe/ 应包含 ProbeClass.m 与 mworks_probe.m，实得 {[p.name for p in probe_m_files]}"
    )

    for mf in m_files + probe_m_files:
        res = check_matlab_balance(mf)
        assert res["ok"] is True

    parsed = parse_lura_class_structure(LURA_M)
    public_static = parsed["sections"]["static_public"]
    public_instance = parsed["sections"]["instance_public"]
    props = parsed["properties"]
    const_props = set(parsed["constant_properties"].keys())

    for mf in m_files[1:]:
        text = mf.read_text(encoding="utf-8")
        cleaned = strip_matlab_comments_and_strings(text)
        if mf.parent.name == "esml_spec":
            assert "addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));" in text, (
                f"{mf.relative_to(REPO_ROOT)} 缺少指向仓库根路径的三级 addpath"
            )
        else:
            assert "addpath(fileparts(fileparts(mfilename('fullpath'))));" in text, (
                f"{mf.relative_to(REPO_ROOT)} 缺少指向仓库根路径的二级 addpath"
            )

        for sm in re.findall(r"\bLura\.([A-Za-z_][A-Za-z0-9_]*)\s*\(", cleaned):
            assert sm in public_static, f"{mf.relative_to(REPO_ROOT)} 调用了未定义的静态方法 Lura.{sm}"

        for cp in re.findall(r"\bLura\.([A-Za-z_][A-Za-z0-9_]*)\b(?!\s*\()", cleaned):
            assert cp in const_props or cp in public_static, (
                f"{mf.relative_to(REPO_ROOT)} 访问了未定义的 Lura 常量属性 Lura.{cp}"
            )

        inst_vars = set(re.findall(r"\b([A-Za-z_][A-Za-z0-9_]*)\s*=\s*Lura\s*\(", cleaned))
        for iv in inst_vars:
            for mem in re.findall(rf"\b{re.escape(iv)}\.([A-Za-z_][A-Za-z0-9_]*)\b", cleaned):
                assert (mem in public_instance) or (mem in props) or (mem in const_props), (
                    f"{mf.relative_to(REPO_ROOT)} 访问了未定义的 Lura 实例成员 {iv}.{mem}"
                )


def test_02_lura_method_inventory_and_safety() -> None:
    """核验 Lura.m 常量版本、属性/方法清单、输入防御守卫、C 指针释放守卫、远端错误包装与 [LURA-LIB-001..005] 完整性。"""
    parsed = parse_lura_class_structure(LURA_M)
    consts = parsed["constant_properties"]
    assert EXPECTED_CONSTANT_PROPERTIES <= set(consts.keys()), (
        f"缺少常量属性：{EXPECTED_CONSTANT_PROPERTIES - set(consts.keys())}"
    )
    assert consts["Version"] == "0.1.0"
    assert consts["EsmlSpecVersion"] == "3.0.1"
    assert consts["RuntimeVersion"] == "3.0.1"
    assert consts["RuntimeDate"] == "20270102"
    assert consts["EsmlXmlNamespace"] == ESML_V3_NS

    assert EXPECTED_PROPERTIES <= parsed["properties"], f"缺少属性：{EXPECTED_PROPERTIES - parsed['properties']}"
    assert EXPECTED_INSTANCE_METHODS <= parsed["sections"]["instance_public"], (
        f"缺少实例方法：{EXPECTED_INSTANCE_METHODS - parsed['sections']['instance_public']}"
    )
    assert EXPECTED_PRIVATE_INSTANCE_METHODS <= parsed["sections"]["instance_private"], (
        f"缺少私有实例方法：{EXPECTED_PRIVATE_INSTANCE_METHODS - parsed['sections']['instance_private']}"
    )
    assert EXPECTED_STATIC_PUBLIC_METHODS <= parsed["sections"]["static_public"], (
        f"缺少静态方法：{EXPECTED_STATIC_PUBLIC_METHODS - parsed['sections']['static_public']}"
    )
    assert EXPECTED_STATIC_PRIVATE_METHODS <= parsed["sections"]["static_private"], (
        f"缺少私有静态辅助：{EXPECTED_STATIC_PRIVATE_METHODS - parsed['sections']['static_private']}"
    )

    # C 指针释放守卫
    free_callers = [
        fn for fn, body in parsed["method_bodies"].items() if "esml_public_free_string" in body
    ]
    assert free_callers == ["take_c_string"], f"esml_public_free_string 只能由 take_c_string 守卫调用，实得 {free_callers}"
    assert "isa(ptr, 'lib.pointer')" in parsed["method_bodies"]["take_c_string"]

    # 统一错误码 [LURA-LIB-001..005] 覆盖
    lura_src = LURA_M.read_text(encoding="utf-8")
    for code_idx in range(1, 6):
        code = f"[LURA-LIB-00{code_idx}]"
        assert code in lura_src, f"Lura.m 缺少规范中文错误码 {code}"

    # 跨语言关键安全守卫核验（W082 Top 2/3/4/5/7/8/9）
    assert "assert_unique_symbol" in parsed["method_bodies"]["Param"]
    assert "assert_unique_symbol" in parsed["method_bodies"]["Var"]
    assert "lbVal > ubVal" in parsed["method_bodies"]["Var"], "Var 缺少 lb <= ub 构造期拦截"
    assert "Lura:InvalidBounds" in parsed["method_bodies"]["Var"]
    assert "'server'" in parsed["method_bodies"]["Lura"], "Lura 构造器应兼容 'server' 别名"
    assert "'server'" in parsed["method_bodies"]["library_run"], "library_run 应兼容 'server' 别名"
    assert "'server'" in parsed["method_bodies"]["run_esml"], "run_esml 应兼容 'server' 别名"
    assert "isfield(found, 'decisions')" in parsed["method_bodies"]["library_load"]
    assert "fluid_domain" in parsed["method_bodies"]["props"], "props 缺少 6 工质三相点物理域护栏"
    assert "fluid_domain" in parsed["method_bodies"]["props_tx"], "props_tx 缺少 6 工质临界点/三相点物理域护栏"
    assert "props_tx" in parsed["method_bodies"]["props"], "props 应支持 ('T', T, 'x', x) 两相分派"
    assert "normalize_solution" in parsed["method_bodies"]["run_local"]
    assert "normalize_solution" in parsed["method_bodies"]["submit_remote_payload"]
    assert "normalize_solution" in parsed["method_bodies"]["solve"]
    assert "try" in parsed["method_bodies"]["submit_remote_payload"] and "[LURA-LIB-005]" in parsed["method_bodies"]["submit_remote_payload"]

    # 跨运行时 FFI 适配层、去 Java 硬依赖与 GNU Octave 便携封装核验（#7）
    assert "ESML_BACKEND" in parsed["method_bodies"]["resolve_backend"]
    for bname in ("'matlab'", "'syslab'", "'python'"):
        assert bname in parsed["method_bodies"]["resolve_backend"], f"resolve_backend 缺少后端 {bname}"
        assert bname in parsed["method_bodies"]["abi_json"], f"abi_json 缺少后端分派 {bname}"

    assert "java.lang.System.getProperty" not in lura_src, (
        "Lura.m 不应残留对 java.lang.System.getProperty 的硬依赖"
    )
    sha_body = parsed["method_bodies"]["sha256_file"]
    for tok in ("hash('sha256'", "usejava('jvm')", "EsmlBridge.sha256_file_bytes", "abi_call_python('sha256_file'", "certutil", "sha256sum"):
        assert tok in sha_body, f"sha256_file 缺少五级回退节点：{tok}"
    for cache_fn in ("runtime_cache_dir", "library_default_cache_base"):
        cbody = parsed["method_bodies"][cache_fn]
        assert "ESML_CACHE_DIR" in cbody and "user_home_dir" in cbody and "tempdir()" in cbody, (
            f"{cache_fn} 必须按序回退 ESML_CACHE_DIR -> USERPROFILE/HOME -> tempdir()"
        )
    uh_body = parsed["method_bodies"]["user_home_dir"]
    assert "USERPROFILE" in uh_body and "HOME" in uh_body

    cleaned_lura = strip_matlab_comments_and_strings(lura_src)
    assert not re.search(r"\bcontains\s*\(", cleaned_lura), "Lura.m 应全部改用便携封装 Lura.str_contains，禁止裸调 contains()"
    assert not re.search(r"\bsplitlines\s*\(", cleaned_lura), "Lura.m 应全部改用便携封装 Lura.str_splitlines，禁止裸调 splitlines()"
    websave_callers = [fn for fn, body in parsed["method_bodies"].items() if "websave(" in strip_matlab_comments_and_strings(body)]
    assert websave_callers == ["download_file"], f"websave 仅允许在便携封装 download_file 中调用，实得 {websave_callers}"
    dl_body = parsed["method_bodies"]["download_file"]
    assert (
        "websave(" in dl_body
        and "urlwrite(" in dl_body
        and "EsmlBridge.download_file_bytes" in dl_body
        and "curl" in dl_body
    ), "download_file 必须按序提供 websave -> urlwrite -> EsmlBridge.download_file_bytes -> curl 四级通道"
    dl_nocmt = "\n".join(ln for ln in dl_body.splitlines() if not ln.strip().startswith("%"))
    assert (
        dl_nocmt.find("websave(")
        < dl_nocmt.find("urlwrite(")
        < dl_nocmt.find("EsmlBridge.download_file_bytes")
        < dl_nocmt.find("curl")
    ), "download_file 通道优先级顺序应为 websave -> urlwrite -> EsmlBridge.download_file_bytes -> curl"

    # MWORKS.Syslab 2026a 终极 4 项静态门禁（0 containers.Map / 0 裸 jsonencode( / 0 裸 ismac / 0 裸标量 jcall）
    assert "containers.Map" not in cleaned_lura and "containers.Map" not in lura_src, (
        "Lura.m 禁止使用 containers.Map（MWORKS.Syslab 2026a 报错 containers 无法识别）"
    )
    assert not re.search(r"\bisKey\s*\(", cleaned_lura), (
        "Lura.m 不应残留依赖 containers.Map 的 isKey() 调用"
    )

    jsonencode_callers = [
        fn
        for fn, body in parsed["method_bodies"].items()
        if re.search(r"\bjsonencode\s*\(", strip_matlab_comments_and_strings(body))
    ]
    assert jsonencode_callers == ["to_json"], (
        f"Lura.m 禁止裸调 jsonencode(，仅允许在便携封装 Lura.to_json 内守卫调用，实得 {jsonencode_callers}"
    )
    to_json_body = parsed["method_bodies"]["to_json"]
    assert "exist('jsonencode', 'builtin')" in to_json_body and "exist('jsonencode', 'file')" in to_json_body
    assert "json_encode_value" in to_json_body
    enc_body = parsed["method_bodies"]["json_encode_value"]
    for req_pred in ("isstruct", "iscell", "ischar", "isstring", "islogical", "isnumeric", "isempty", "json_escape_str"):
        assert req_pred in enc_body, f"Lura.json_encode_value 缺少 {req_pred} 分支"

    ismac_callers = [
        fn
        for fn, body in parsed["method_bodies"].items()
        if re.search(r"\bismac\b", strip_matlab_comments_and_strings(body))
    ]
    assert ismac_callers == ["is_mac"], (
        f"Lura.m 禁止裸用 ismac，仅允许在便携守卫 Lura.is_mac() 内调用，实得 {ismac_callers}"
    )
    is_mac_body = parsed["method_bodies"]["is_mac"]
    assert "exist('ismac', 'builtin')" in is_mac_body and "exist('ismac', 'file')" in is_mac_body

    # 逐一校验全文件所有 jcall(...) 调用：第 4 个及之后实参必须显式包裹 Julia(...)，严禁传裸 M 标量
    syslab_body = parsed["method_bodies"]["abi_call_syslab"]
    for wrapped_arg in (
        "Julia(logical(toXml), 'Bool')",
        "Julia(double(T), 'Float64')",
        "Julia(double(p), 'Float64')",
        "Julia(double(x), 'Float64')",
    ):
        assert wrapped_arg in syslab_body, f"abi_call_syslab 缺少显式 Julia 标量包装：{wrapped_arg}"

    def _split_top_level_args(arg_str: str) -> list[str]:
        args: list[str] = []
        depth = 0
        cur: list[str] = []
        for ch in arg_str:
            if ch in "([{":
                depth += 1
                cur.append(ch)
            elif ch in ")]}":
                depth -= 1
                cur.append(ch)
            elif ch == "," and depth == 0:
                args.append("".join(cur).strip())
                cur = []
            else:
                cur.append(ch)
        tail = "".join(cur).strip()
        if tail:
            args.append(tail)
        return args

    jcall_checked = 0
    for jm in re.finditer(r"\bjcall\s*\(", cleaned_lura):
        pos = jm.end()
        depth = 1
        while pos < len(cleaned_lura) and depth > 0:
            if cleaned_lura[pos] == "(":
                depth += 1
            elif cleaned_lura[pos] == ")":
                depth -= 1
            pos += 1
        assert depth == 0, "jcall(...) 括号未闭合"
        call_args = _split_top_level_args(cleaned_lura[jm.end() : pos - 1])
        jcall_checked += 1
        for extra_arg in call_args[3:]:
            assert re.match(r"^Julia\s*\(", extra_arg), (
                f"jcall 检测到未包裹 Julia(...) 的裸实参：{extra_arg!r}（完整参数：{call_args}）"
            )
    assert jcall_checked >= 11, f"预期至少校验 11 处 jcall 调用，实得 {jcall_checked}"

    # 远端模式缺失 webread/webwrite/weboptions 前置守卫核验
    assert "assert_web_http_available" in parsed["method_bodies"]["run_remote"]
    assert "assert_web_http_available" in parsed["method_bodies"]["submit_remote_payload"]
    web_guard_body = parsed["method_bodies"]["assert_web_http_available"]
    for tok in ("webread", "webwrite", "weboptions", "2026a", "2026b", "[LURA-LIB-005]"):
        assert tok in web_guard_body, f"assert_web_http_available 缺少关键提示或检测项：{tok}"
    assert "read_url_text" in parsed["method_bodies"]["install_runtime"]
    assert "read_url_text" in parsed["method_bodies"]["library_fetch"]

    # README 包含 MWORKS.Syslab 2026a 实测 CLI 用法
    readme_txt = (REPO_ROOT / "README.md").read_text(encoding="utf-8")
    for cli_tok in ("SYSLAB_VERSION=26.1.2", "mlang.bat", "julia-1.9.3\\bin"):
        assert cli_tok in readme_txt, f"README.md 缺少 MWORKS.Syslab 2026a 实测 CLI 关键项：{cli_tok}"


def test_03_c_abi_header_and_runtime_so_integrity() -> None:
    """核验 include/esml_public.h、运行库 C-ABI/SHA-256 指纹及 W077 P0-1 仓库零二进制/许可合规边界。"""
    # 1. W077 P0-1：验证 Git 仓库严格遵守 RUNTIME_LICENSE.md（绝不跟踪专有 .so/.dll/.dylib/.whl）
    tracked = subprocess.check_output(["git", "-C", str(REPO_ROOT), "ls-files"], text=True).splitlines()
    tracked_bins = [f for f in tracked if f.endswith((".so", ".dll", ".dylib", ".whl"))]
    assert not tracked_bins, f"违反 RUNTIME_LICENSE.md：Git 仓库不应跟踪专有二进制文件：{tracked_bins}"

    gitignore_txt = (REPO_ROOT / ".gitignore").read_text(encoding="utf-8")
    for pat in ("*.so", "*.dll", "*.dylib"):
        assert pat in gitignore_txt, f".gitignore 缺少专有运行库忽略规则 {pat}"

    # 2. 法律声明文件存在性、LF 换行与命名规范校验（W077 P2-2 / P2-5）
    for lf_name in ("LICENSE", "NOTICE", "RUNTIME_LICENSE.md"):
        raw = (REPO_ROOT / lf_name).read_bytes()
        assert len(raw) > 100 and b"\r\n" not in raw, f"{lf_name} 缺失或混入 CRLF 换行"
    notice_txt = (REPO_ROOT / "NOTICE").read_text(encoding="utf-8")
    assert "libesml_public" not in notice_txt, "NOTICE 不应残留旧运行库名"
    assert RUNTIME_FILENAME_LINUX in notice_txt and RUNTIME_FILENAME_WIN in notice_txt
    assert "Apache License 2.0" in notice_txt and "RUNTIME_LICENSE.md" in notice_txt
    rt_lic_txt = (REPO_ROOT / "RUNTIME_LICENSE.md").read_text(encoding="utf-8")
    assert "不包含在 Git 源代码仓库中" in rt_lic_txt
    assert RUNTIME_FILENAME_LINUX in rt_lic_txt and RUNTIME_FILENAME_WIN in rt_lic_txt

    # 3. C 头文件 9 符号、跨平台动态库（Linux .so / Windows .dll）导出符号、SHA-256 指纹与 Lura.m calllib 100% 对齐
    assert _platform_runtime_spec("linux") == (RUNTIME_FILENAME_LINUX, RUNTIME_SHA256_LINUX)
    assert _platform_runtime_spec("win32") == (RUNTIME_FILENAME_WIN, RUNTIME_SHA256_WIN)
    win_cands = _candidate_runtime_paths("win32")
    assert any(p == REPO_ROOT / "deps" / RUNTIME_FILENAME_WIN for p in win_cands)
    assert any(p == pathlib.Path.home() / ".cache" / "esml" / RUNTIME_FILENAME_WIN for p in win_cands)

    hdr_src = HEADER_H.read_text(encoding="utf-8")
    hdr_syms = set(re.findall(r"\b(esml_public_[a-z0-9_]+)\s*\(", hdr_src))
    assert len(hdr_syms) == 9, f"esml_public.h 应声明 9 个 C-ABI 符号，实得 {sorted(hdr_syms)}"

    _, expected_sha = _platform_runtime_spec()
    lib_path = _resolve_runtime_path()
    actual_sha = hashlib.sha256(lib_path.read_bytes()).hexdigest().lower()
    assert actual_sha == expected_sha, f"运行库 {lib_path.name} SHA-256 不匹配：期望 {expected_sha}，实得 {actual_sha}"

    # 跨平台符号存在性校验（ctypes 在 Windows DLL 与 Linux .so 上均可直接验证；Linux 若有 nm 则交叉复核）
    cdll_probe = ctypes.CDLL(str(lib_path))
    missing_syms = [s for s in sorted(hdr_syms) if not hasattr(cdll_probe, s)]
    assert not missing_syms, f"动态库 {lib_path.name} 缺少头文件声明符号：{missing_syms}"
    if sys.platform.startswith("linux") and shutil.which("nm"):
        nm_out = subprocess.check_output(["nm", "-D", str(lib_path)], text=True)
        exported = set(re.findall(r"\b(esml_public_[a-z0-9_]+)\b", nm_out))
        assert hdr_syms <= exported, f"nm -D 检出动态库缺少符号：{hdr_syms - exported}"

    lura_src = LURA_M.read_text(encoding="utf-8")
    called_syms = set(re.findall(r"calllib\(\s*'libesml_public'\s*,\s*'(esml_public_[a-z0-9_]+)'", lura_src))
    assert hdr_syms == called_syms, f"Lura.m calllib 覆盖与 esml_public.h 不一致：缺={hdr_syms - called_syms} 多={called_syms - hdr_syms}"

    assert RUNTIME_SHA256_LINUX in lura_src, "Lura.m 缺少 Linux x86_64 钉死 SHA-256"
    assert RUNTIME_SHA256_WIN in lura_src, "Lura.m 缺少 Windows x86_64 钉死 SHA-256"

    for sibling in (
        REPO_ROOT.parent / "pylura" / "src" / "pylura" / "stdlib.py",
        REPO_ROOT.parent / "Lura.jl" / "src" / "ffi.jl",
    ):
        if sibling.is_file():
            stxt = sibling.read_text(encoding="utf-8")
            assert RUNTIME_SHA256_LINUX in stxt, f"与 {sibling} 的 Linux SHA-256 不一致"
            assert RUNTIME_SHA256_WIN in stxt, f"与 {sibling} 的 Windows SHA-256 不一致"

    rt = NativeLibEsml(lib_path)
    assert rt.abi_version() == 3
    assert rt.engine_version() == "3.0.1"
    assert rt.allowed_fluids() == ["water", "air", "co2", "r134a", "nh3", "ch4"]


def test_04_esml_server_url_isolation_and_runtime_naming() -> None:
    """核验 ESML_SERVER_URL 铁律（仅用于远端求解、禁止下载引用、禁止旧环境变量静默兜底）及运行库命名规范。"""
    parsed = parse_lura_class_structure(LURA_M)
    lura_src = LURA_M.read_text(encoding="utf-8")

    # 严格禁止读取已废弃环境变量 ESML_SERVER（W077 P1-5）
    assert "getenv('ESML_SERVER')" not in lura_src, "Lura.m 应严格仅认 ESML_SERVER_URL，禁止兜底旧变量 ESML_SERVER"

    for dl_fn in ("esml_distribution_bases", "install_runtime", "library_fetch"):
        body = strip_matlab_comments_and_strings(parsed["method_bodies"][dl_fn])
        raw_body = parsed["method_bodies"][dl_fn]
        assert "getenv('ESML_SERVER" not in raw_body, f"下载方法 {dl_fn} 违规读取 ESML_SERVER*"
        assert "resolve_host" not in body, f"下载方法 {dl_fn} 违规调用 resolve_host"

    assert "getenv('ESML_SERVER_URL')" in parsed["method_bodies"]["resolve_host"]
    assert "[LURA-LIB-005]" in parsed["method_bodies"]["resolve_host"]
    assert "getenv('ESML_SERVER_URL')" in parsed["method_bodies"]["library_run"]

    dist_body = parsed["method_bodies"]["esml_distribution_bases"]
    assert "https://www.ai4energy.cn/esml/v3/" in dist_body

    # install_runtime 强制 SHA-256 校验且兼容 SHA256SUMS.txt / SHA256SUMS
    inst_body = parsed["method_bodies"]["install_runtime"]
    assert "SHA256SUMS.txt" in inst_body and "SHA256SUMS" in inst_body
    assert "default_platform_sha256" in inst_body and "[LURA-LIB-004]" in inst_body
    assert "movefile(tmpDest, dest" in inst_body

    rf_body = parsed["method_bodies"]["runtime_filename"]
    assert "Lura.RuntimeVersion" in rf_body and "Lura.RuntimeDate" in rf_body
    assert "libesml-%s-%s-linux-x86_64.so" in rf_body
    assert "esml-%s-%s-windows-x86_64.dll" in rf_body


def test_05_infer_type_units_against_real_runtime() -> None:
    """从 Lura.m 解析全部 infer_type 单位-类型映射，逐一经真实 libesml 内核验证 100% 通过。"""
    lura_src = LURA_M.read_text(encoding="utf-8")
    assert "MassFlowRate" not in lura_src, "Lura.m 不应再残留错误的 MassFlowRate 类型名"

    unit_map = parse_infer_type_table(lura_src)
    assert len(unit_map) >= 57, f"预期至少 57 个标准单位映射，实得 {len(unit_map)}"
    assert unit_map.get("kg/s") == "MassFlow", f"kg/s 应映射为 MassFlow，实得 {unit_map.get('kg/s')}"

    rt = _get_native_runtime()
    failures: list[tuple[str, str, str]] = []
    for unit, ty in unit_map.items():
        esml = (
            'esml UnitVerify version "3.0.1"\n'
            "model M {\n"
            f"  param p : {ty} [{unit}] = 1.0\n"
            f"  var x : {ty} [{unit}] init 1.0\n"
            "  eq e1 : x = p\n"
            "}\n"
            "system S { inst m : M }\n"
            f"task t : steady (system=S) {{ obs m.x [{unit}] }}\n"
        )
        chk = rt.check(esml)
        if not chk.get("ok"):
            failures.append((unit, ty, str(chk.get("message"))))
    assert not failures, f"存在无法通过真实内核量纲检查的单位映射：{failures}"


def test_06_13_layer_esml_spec_parity_and_real_execution() -> None:
    """校验 13 层 examples/esml_spec/*.m 对齐、缩减空间优化 KKT 精确解、多时间单位、仿射边界与真实内核全层数值实跑。"""
    spec_dir = REPO_ROOT / "examples" / "esml_spec"
    actual_stems = sorted(p.stem for p in spec_dir.glob("*.m"))
    assert actual_stems == EXPECTED_13_SPEC_STEMS, f"13 层示例清单不匹配：{actual_stems}"

    readme_txt = (spec_dir / "README.md").read_text(encoding="utf-8")
    for stem in EXPECTED_13_SPEC_STEMS:
        assert f"{stem}.m" in readme_txt, f"examples/esml_spec/README.md 缺少索引 {stem}.m"

    for sib_dir, ext in (
        (REPO_ROOT.parent / "pylura" / "examples" / "esml_spec", ".py"),
        (REPO_ROOT.parent / "Lura.jl" / "examples" / "esml_spec", ".jl"),
        (REPO_ROOT.parent / "Lura.ts" / "examples" / "esml_spec", ".ts"),
    ):
        if sib_dir.is_dir():
            sib_stems = sorted(p.stem for p in sib_dir.glob(f"*{ext}"))
            assert sib_stems == EXPECTED_13_SPEC_STEMS, f"与 {sib_dir} 的 13 层示例命名不一致"

    rt = _get_native_runtime()
    unit_map = parse_infer_type_table(LURA_M.read_text(encoding="utf-8"))

    # 01_D_skeleton & ex01
    m01 = LuraMatlabMirror("SkeletonDemo", unit_map)
    m01.Param("T_in", 300.0)
    m01.Param("dT", 25.0)
    m01.Var("T_out", 300.0)
    m01.Equation("T_out = T_in + dT")
    src01 = m01.to_esml()
    assert 'esml SkeletonDemo version "3.0.1"' in src01
    assert rt.check(src01)["ok"] is True
    r01 = rt.run(src01)
    assert r01["ok"] and abs(r01["observables"]["m.T_out"] - 325.0) < 1e-6
    assert strip_obs_key("m.T_out") == "T_out"
    xml01 = rt.fmt(src01, to_xml=True)
    assert xml01["ok"] and f'xmlns="{ESML_V3_NS}"' in xml01["text"]

    # 02_L0_type_unit（含带物理单位的下界 lb=0.0 及 °C 别名规范化）& sol.values 清洗键名核验
    m02 = LuraMatlabMirror("UnitConvertDemo", unit_map)
    m02.Param("P_in", 1.2, "MPa")
    m02.Param("dP", 150.0, "kPa")
    m02.Var("P_out", 1.0, lb=0.0, unit="MPa")
    m02.Equation("P_out = P_in - dP")
    src02 = m02.to_esml()
    assert rt.check(src02)["ok"] is True
    r02 = rt.run(src02)
    p_key = next(k for k in r02["observables"] if "P_out" in k)
    assert strip_obs_key(p_key) == "P_out"
    assert r02["ok"] and abs(r02["observables"][p_key] - 1.05) < 1e-6

    # 03_L1_expr_equation（非线性方程 + 一阶 ODE + 动态轨迹 + 多时间单位 h/min）
    m03a = LuraMatlabMirror("NonlinearEq", unit_map)
    m03a.Var("x", 1.5, lb=0.0)
    m03a.Equation("x^2 + x = 6.0")
    r03a = rt.run(m03a.to_esml())
    assert r03a["ok"] and abs(r03a["observables"]["m.x"] - 2.0) < 1e-5

    for tu in ("s", "min", "h"):
        m03b = LuraMatlabMirror("DecayODE", unit_map)
        m03b.set_tspan(0.0, 4.0, tu)
        m03b.Param("tau", 2.0, tu)
        m03b.Var("y", 1.0)
        m03b.Equation("der(y) = -y / tau")
        r03b = rt.run(m03b.to_esml())
        assert r03b["ok"] and abs(r03b["observables"]["m.y"] - math.exp(-2.0)) < 1e-2
        traj = r03b["details"]["trajectory"]
        assert len(traj["t"]) >= 10 and "m.y" in traj["series"]
        assert abs(traj["series"]["m.y"][-1] - math.exp(-2.0)) < 1e-2

    # 04_L2_discrete_bounds
    m04 = LuraMatlabMirror("BoundsConDemo", unit_map)
    m04.Var("x", 2.0, lb=1.0, ub=5.0)
    m04.Var("y", 2.0, lb=0.0, ub=5.0)
    m04.Equation("x + y >= 4.0")
    m04.Minimize("x^2 + 2.0 * y^2")
    r04 = rt.run(m04.to_esml())
    assert r04["ok"] and abs(r04["observables"]["m.x"] + r04["observables"]["m.y"] - 4.0) < 1e-3

    # 05_L3_model_optimize（W082 Top 1 缩减空间精确 KKT 最优解校验：P1*=65, P2*=35, obj*=83.25）
    m05 = LuraMatlabMirror("TwoUnitDispatch", unit_map)
    m05.Param("load", 100.0)
    m05.Var("P1", 50.0, lb=10.0, ub=80.0)
    m05.Var("P2", 50.0, lb=10.0, ub=80.0)
    m05.Equation("P1 + P2 = load")
    m05.Minimize("0.01 * P1^2 + 0.2 * P1 + 0.02 * P2^2 + 0.1 * P2")
    src05 = m05.to_esml()
    assert "decision var P1" in src05 and "var P2 : Real" in src05 and "eq e1 : P1 + P2 = load" in src05
    r05 = rt.run(src05)
    assert r05["ok"]
    assert abs(r05["observables"]["m.P1"] - 65.0) < 1e-2, f"P1 未达 KKT 最优解：{r05}"
    assert abs(r05["observables"]["m.P2"] - 35.0) < 1e-2, f"P2 未达 KKT 最优解：{r05}"
    assert abs(r05["objective"] - 83.25) < 1e-2, f"目标值未达 KKT 最优解 83.25：{r05}"

    # 显式 decision=true/false 与活跃状态变量下界（P1 in [10,90], P2 in [40,80] -> KKT P1*=60, P2*=40, obj*=84.0）
    m05_act = LuraMatlabMirror("ActiveStateBoundOpt", unit_map)
    m05_act.Param("load", 100.0)
    m05_act.Var("P1", 50.0, lb=10.0, ub=90.0, decision=1.0)
    m05_act.Var("P2", 50.0, lb=40.0, ub=80.0, decision=0.0)
    m05_act.Equation("P1 + P2 = load")
    m05_act.Minimize("0.01 * P1^2 + 0.2 * P1 + 0.02 * P2^2 + 0.1 * P2")
    r05_act = rt.run(m05_act.to_esml())
    assert r05_act["ok"]
    assert abs(r05_act["observables"]["m.P1"] - 60.0) < 1e-2, f"活跃状态界未生效：{r05_act}"
    assert abs(r05_act["observables"]["m.P2"] - 40.0) < 1e-2, f"活跃状态界未生效：{r05_act}"
    assert abs(r05_act["objective"] - 84.0) < 1e-2

    # 仿射单位 °C/degC 与前导下划线变量防 ESML-P005 双下划线检验
    m_aff = LuraMatlabMirror("my-hyphen-model", unit_map)
    m_aff.Param("T_set", 25.0, "°C")
    m_aff.Var("_T_out", 20.0, lb=10.0, ub=80.0, unit="°C")
    m_aff.Equation("_T_out = T_set")
    src_aff = m_aff.to_esml()
    assert "__" not in src_aff and "esml my_hyphen_model" in src_aff
    assert rt.check(src_aff)["ok"] is True
    r_aff = rt.run(src_aff)
    assert r_aff["ok"] and abs(r_aff["observables"]["m._T_out [degC]"] - 25.0) < 1e-6

    # 06_L4_port_component
    txt06 = (spec_dir / "06_L4_port_component.m").read_text(encoding="utf-8")
    esml06_lines = re.findall(r"^\s*'([^']*)'\s*(?:,|\.\.\.)", txt06, re.M)
    esml06 = "\n".join(esml06_lines)
    assert "model HeaterBlock" in esml06
    assert rt.check(esml06)["ok"] is True
    r06 = rt.run(esml06)
    assert r06["ok"] and abs(r06["observables"]["htr.Q_kw"] - 418.6) < 1e-4

    # 07_L5_instance_system
    m07 = LuraMatlabMirror("ParallelHeaters", unit_map)
    m07.Param("T_in", 300.0)
    m07.Param("Q1", 100.0)
    m07.Param("Q2", 150.0)
    m07.Param("mc", 10.0)
    m07.Var("T1", 310.0)
    m07.Var("T2", 315.0)
    m07.Var("T_mix", 312.0)
    m07.Equations(["T1 = T_in + Q1 / mc", "T2 = T_in + Q2 / mc", "T_mix = 0.5 * (T1 + T2)"])
    r07 = rt.run(m07.to_esml())
    assert r07["ok"] and abs(r07["observables"]["m.T_mix"] - 312.5) < 1e-6

    # 08_L6_connect_flowsheet
    m08 = LuraMatlabMirror("RankineConnect", unit_map)
    m08.Param("m_dot", 2.0)
    m08.Param("h1", 125.7e3)
    m08.Param("w_pump", 1.125e3)
    m08.Param("h3", 3106.0e3)
    m08.Param("dh_iso", 400.0e3)
    m08.Param("eta_t", 0.85)
    m08.Var("h2", 127.0e3)
    m08.Var("h4", 2766.0e3)
    m08.Var("W_net", 600.0e3)
    m08.Equations([
        "h2 = h1 + w_pump",
        "h4 = h3 - eta_t * dh_iso",
        "W_net = m_dot * ((h3 - h4) - w_pump)",
    ])
    r08 = rt.run(m08.to_esml())
    assert r08["ok"] and abs(r08["observables"]["m.W_net"] - 677.75e3) < 1e2

    # 09_L7_partition_multi_unit
    m09 = LuraMatlabMirror("TwoStagePartition", unit_map)
    m09.Param("T0", 300.0)
    m09.Param("dT1", 40.0)
    m09.Param("dT2", 35.0)
    m09.Var("T1", 320.0)
    m09.Var("T2", 360.0)
    m09.Equations(["T1 = T0 + dT1", "T2 = T1 + dT2"])
    r09 = rt.run(m09.to_esml())
    assert r09["ok"] and abs(r09["observables"]["m.T2"] - 375.0) < 1e-6

    # 10_L8_function_props & ex02（6 工质合法域实测 + props_expr 符号反算）
    hw = rt.props_tp("h", "water", 373.15, 101325.0)["value"]
    rco2 = rt.props_tp("rho", "co2", 320.0, 8.0e6)["value"]
    hwet = rt.props_tx("h", "water", 373.15, 0.5)["value"]
    assert hw > 400e3 and rco2 > 150.0 and 1.0e6 < hwet < hw
    h_liq = rt.props_tx("h", "water", 373.15, 0.0)["value"]
    h_vap = rt.props_tx("h", "water", 373.15, 1.0)["value"]
    assert h_liq < hwet < h_vap
    for fl, T_sample in (("water", 373.15), ("air", 300.0), ("co2", 310.0), ("r134a", 300.0), ("nh3", 300.0), ("ch4", 300.0)):
        pr = rt.props_tp("h", fl, T_sample, 101325.0)
        assert pr["ok"] and math.isfinite(pr["value"]), f"工质 {fl} 合法点查表失败：{pr}"

    m10 = LuraMatlabMirror("InverseTemp", unit_map)
    m10.Param("p", 1.0e6)
    m10.Param("h_target", 3.0e6)
    m10.Var("T_sol", 550.0, lb=460.0, ub=800.0)
    m10.Equation("props.tp_water_h(T_sol, p) = h_target")
    r10 = rt.run(m10.to_esml())
    assert r10["ok"] and 540.0 < r10["observables"]["m.T_sol"] < 560.0

    # 11_L9_method_schedule
    m11 = LuraMatlabMirror("ScheduleCheck", unit_map)
    m11.Param("a", 5.0)
    m11.Var("x", 4.0, lb=0.5, ub=10.0)
    m11.Equation("x^2 = a * x")
    src11 = m11.to_esml()
    assert rt.check(src11)["ok"] is True
    r11 = rt.run(src11)
    assert r11["ok"] and abs(r11["observables"]["m.x"] - 5.0) < 1e-5

    # 12_T_tasks_multi（含 obs 过滤与 solver 选项校验）
    m12 = LuraMatlabMirror("MultiTaskSpec", unit_map)
    m12.Param("T_in", 300.0)
    m12.Param("dT", 45.0)
    m12.Var("T_out", 300.0)
    m12.Equation("T_out = T_in + dT")
    m12.Task("design_point", "steady", obs=["T_out"], solver="auto")
    src12 = m12.to_esml()
    assert "task design_point : steady (system=S)" in src12 and "solver auto" in src12
    assert rt.check(src12)["ok"] is True
    r12 = rt.run(src12, task="design_point")
    assert r12["ok"] and abs(r12["observables"]["m.T_out"] - 345.0) < 1e-6

    # 13_X_use_roundtrip
    m13 = LuraMatlabMirror("ReuseDemo", unit_map)
    m13.Param("k", 3.0)
    m13.Var("x", 1.0)
    m13.Equation("x = 2.0 * k + 1.0")
    xml13 = rt.fmt(m13.to_esml(), to_xml=True)["text"]
    assert f'xmlns="{ESML_V3_NS}"' in xml13
    r13_xml = rt.run(xml13)
    esml13_back = rt.fmt(xml13, to_xml=False)["text"]
    r13_esml = rt.run(esml13_back)
    assert r13_xml["ok"] and abs(r13_xml["observables"]["m.x"] - 7.0) < 1e-6
    assert r13_esml["ok"] and abs(r13_esml["observables"]["m.x"] - 7.0) < 1e-6


def test_07_ex10_library_load_consistency_and_real_run() -> None:
    """校验 examples/ex10_library_load.m 静态守卫顺序，并对接真实标准组件库与 libesml 实跑验证。"""
    ex10_path = REPO_ROOT / "examples" / "ex10_library_load.m"
    ex10_txt = ex10_path.read_text(encoding="utf-8")

    pos_guard = ex10_txt.find("isfield(obs, 'chiller_cap_ft')")
    pos_access = ex10_txt.find("obs.chiller_cap_ft")
    assert pos_guard != -1 and pos_access != -1 and pos_guard < pos_access, (
        "ex10_library_load.m 必须在读取 obs.chiller_cap_ft 前先进行 isfield 守卫检查"
    )
    for required_call in (
        "Lura.library_search(",
        "Lura.library_load(",
        "Lura.library_check(",
        "Lura.library_run(",
        "Lura.library_to_esml(",
        "Lura.library_to_xml(",
    ):
        assert required_call in ex10_txt, f"ex10_library_load.m 缺少关键调用 {required_call}"

    cand_roots: list[pathlib.Path] = []
    env_p = os.environ.get("ESML_LIBRARY_PATH", "").strip()
    if env_p:
        cand_roots.extend(pathlib.Path(p) for p in env_p.split(os.pathsep) if p.strip())
    cand_roots.append(REPO_ROOT.parent / "esml-libraries")
    cand_roots.append(REPO_ROOT.parent / "ai4e-libraries")
    lib_root = next((p for p in cand_roots if (p / "catalog.json").is_file()), None)
    if lib_root is None:
        return

    cat = json.loads((lib_root / "catalog.json").read_text(encoding="utf-8"))
    vis_file = lib_root / "06-buildings-hvac" / "visual-3nf.json"
    vis_data = json.loads(vis_file.read_text(encoding="utf-8"))
    vis_by_cid = {b["component_id"]: b for b in vis_data.get("bindings", [])}

    target_id = "06-buildings-hvac/hvac/electric-eir:ElectricEirChiller"
    hits = []
    for c in cat["components"]:
        if c.get("discipline", "").lower() != "hvac":
            continue
        if c.get("tier", "").lower() != "community":
            continue
        vb = vis_by_cid.get(c["component_id"], {})
        hay = " ".join(
            str(x)
            for x in (
                c.get("component_id", ""),
                c.get("model_name", ""),
                c.get("domain", ""),
                c.get("discipline", ""),
                vb.get("display_name", ""),
                vb.get("short_desc", ""),
                c.get("description", ""),
                vb.get("tag_prefix", ""),
                vb.get("icon_key", ""),
            )
        ).lower()
        if "冷水机组" in hay:
            hits.append(c)
    assert any(h["component_id"] == target_id for h in hits), "按中文关键词检索未命中 ElectricEirChiller"

    comp = next(c for c in cat["components"] if c["component_id"] == target_id)
    vb = vis_by_cid[target_id]
    assert vb["icon_key"] == "CoolingCoil"
    assert len(vb.get("params", [])) >= 3
    assert any(t["name"] == "verify_steady" for t in comp.get("tasks", []))

    esml_src = (lib_root / comp["esml_path"]).read_text(encoding="utf-8")
    rt = _get_native_runtime()
    chk = rt.check(esml_src)
    assert chk["ok"] is True

    sol = rt.run(esml_src, task="verify_steady")
    assert sol["ok"] is True
    assert matlab_valid_field("chiller.cap_ft") == "chiller_cap_ft"
    assert abs(sol["observables"]["chiller.cap_ft"] - 1.000136622666169) < 1e-9
    assert abs(sol["observables"]["chiller.cop_oper"] - 5.599204361249919) < 1e-6

    esml_fmt = rt.fmt(esml_src, to_xml=False)["text"]
    xml_fmt = rt.fmt(esml_src, to_xml=True)["text"]
    assert "model ElectricEirChiller" in esml_fmt
    assert f'xmlns="{ESML_V3_NS}"' in xml_fmt


def test_08_branding_forbidden_terms_and_chinese_docs() -> None:
    """全仓门禁检查：品牌拼写 Ai4Energy、官方署名、零禁词/零第三方竞品名、中文文档覆盖率。"""
    wrong_brand = "AI" + "4Energy"
    banned_internal = [
        "da" + "yu",
        "pyda" + "yu",
        "\u8584\u58f3",
        "\u4e00\u9c7c\u56db\u5403",
        "\u58f3\u5f00\u6e90",
        "\u82af\u4e13\u6709",
        "ae" + "ml",
    ]
    banned_third_party = [
        "As" + "pen",
        "HY" + "SYS",
        "Mode" + "lica",
        "Dy" + "mola",
        "OpenMode" + "lica",
        "Simu" + "link",
        "GA" + "MS",
        "IPO" + "PT",
        "Cool" + "Prop",
        "REF" + "PROP",
        "Pyo" + "mo",
        "Ju" + "MP",
        "CasA" + "Di",
        "TRN" + "SYS",
        "Energy" + "Plus",
        "Flu" + "ent",
        "COM" + "SOL",
        "Pro" + "II",
        "EE" + "S",
        "DAE" + "Tools",
        "GEK" + "KO",
        "Modeling" + "Toolkit",
    ]

    text_files = [
        p
        for p in sorted(REPO_ROOT.rglob("*"))
        if p.is_file()
        and ".git" not in p.parts
        and ".pytest_cache" not in p.parts
        and "__pycache__" not in p.parts
        and p.suffix not in {".so", ".dll", ".dylib", ".pyc", ".whl"}
    ]

    violations: list[str] = []
    for fp in text_files:
        content = fp.read_text(encoding="utf-8")
        rel = str(fp.relative_to(REPO_ROOT))
        if wrong_brand in content:
            violations.append(f"{rel}: 检测到违规品牌拼写")
        low = content.lower()
        for tok in banned_internal:
            if tok.lower() in low:
                violations.append(f"{rel}: 检测到内部禁词")
        for tp in banned_third_party:
            if re.search(rf"\b{re.escape(tp)}\b", content, re.IGNORECASE):
                violations.append(f"{rel}: 检测到第三方商业/外部工具名称 ({tp})")
    assert not violations, "品牌/禁词红线门禁失败：\n" + "\n".join(violations)

    for must_sign in (
        REPO_ROOT / "README.md",
        REPO_ROOT / "NOTICE",
        REPO_ROOT / "Lura.m",
        REPO_ROOT / "deps" / "README.md",
        REPO_ROOT / "examples" / "esml_spec" / "README.md",
        REPO_ROOT / "examples" / "ex10_library_load.m",
        PYTHON_BRIDGE,
        JULIA_BRIDGE,
        JULIA_BRIDGE_TEST,
        PROBE_DIR / "mworks_probe.m",
        PROBE_DIR / "ProbeClass.m",
    ):
        txt = must_sign.read_text(encoding="utf-8")
        assert OFFICIAL_ATTRIBUTION in txt, f"{must_sign.relative_to(REPO_ROOT)} 缺少官方单位署名"

    zh_re = re.compile(r"[\u4e00-\u9fff]")
    for mf in sorted((REPO_ROOT / "examples").rglob("*.m")):
        comment_lines = [ln for ln in mf.read_text(encoding="utf-8").splitlines() if ln.strip().startswith("%")]
        zh_comments = [ln for ln in comment_lines if zh_re.search(ln)]
        assert len(zh_comments) >= 3, f"{mf.relative_to(REPO_ROOT)} 中文注释不足（实得 {len(zh_comments)} 行）"


def test_09_python_and_julia_bridges_real_execution() -> None:
    """真实调用 bridges/esml_bridge.py 与 bridges/EsmlBridge.jl（含 --one / 文件通道 / stdin / 缺失库报错 / Julia 实跑）。"""
    assert PYTHON_BRIDGE.is_file(), "缺少 bridges/esml_bridge.py"
    assert JULIA_BRIDGE.is_file(), "缺少 bridges/EsmlBridge.jl"
    assert JULIA_BRIDGE_TEST.is_file(), "缺少 tests/probe/bridge_test.jl"
    model_xml_path = PROBE_DIR / "model.xml"
    assert model_xml_path.is_file(), "缺少 tests/probe/model.xml"

    lib_path = _resolve_runtime_path()
    _, expected_sha = _platform_runtime_spec()
    rt = NativeLibEsml(lib_path)

    # 1. Python 桥：--one 模式全操作校验
    def run_py_one(payload: dict[str, Any], lib_override: Optional[str] = None) -> tuple[int, dict[str, Any]]:
        cmd = [sys.executable, str(PYTHON_BRIDGE), "--lib", lib_override or str(lib_path), "--one", json.dumps(payload)]
        proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8")
        return proc.returncode, json.loads(proc.stdout.strip())

    rc, out_abi = run_py_one({"op": "abi"})
    assert rc == 0 and out_abi == {"ok": True, "value": 3}, out_abi
    rc, out_ver = run_py_one({"op": "version"})
    assert rc == 0 and out_ver["ok"] and out_ver["value"].strip() == "3.0.1", out_ver
    rc, out_fl = run_py_one({"op": "fluids"})
    assert rc == 0 and out_fl["ok"] and json.loads(out_fl["value"]) == ["water", "air", "co2", "r134a", "nh3", "ch4"]

    rc, out_tp = run_py_one({"op": "props_tp", "prop": "h", "fluid": "water", "T": 300.0, "p": 101325.0})
    assert rc == 0 and out_tp["ok"]
    tp_val = json.loads(out_tp["value"])["value"]
    native_tp = rt.props_tp("h", "water", 300.0, 101325.0)["value"]
    assert tp_val == native_tp and abs(tp_val - 112665.0434185398) < 1e-9

    rc, out_tx = run_py_one({"op": "props_tx", "prop": "h", "fluid": "water", "T": 373.15, "x": 0.5})
    assert rc == 0 and out_tx["ok"]
    tx_val = json.loads(out_tx["value"])["value"]
    assert tx_val == rt.props_tx("h", "water", 373.15, 0.5)["value"]

    # sha256_file 即使在动态库不存在时也必须成功（用于 Lura.install_runtime 下载校验）
    missing_lib = str(REPO_ROOT / "deps" / "__definitely_missing_runtime__.bin")
    rc, out_sha = run_py_one({"op": "sha256_file", "path": str(lib_path)}, lib_override=missing_lib)
    assert rc == 0 and out_sha == {"ok": True, "value": expected_sha}, out_sha

    # 动态库缺失时，C-ABI 操作必须返回 FileNotFoundError 且退出码为 1
    rc, out_miss = run_py_one({"op": "abi"}, lib_override=missing_lib)
    assert rc == 1 and out_miss["ok"] is False and "FileNotFoundError" in out_miss["error"], out_miss

    # 2. Python 桥：--request-file / --response-file 通道（Lura.m 实际调用方式）+ model.xml 求解
    xml_bytes = model_xml_path.read_bytes()
    with tempfile.TemporaryDirectory() as td:
        req_f = pathlib.Path(td) / "req.json"
        resp_f = pathlib.Path(td) / "resp.json"
        for op_payload, checker in [
            (
                {"op": "check", "src": base64.b64encode(xml_bytes).decode("ascii")},
                lambda v: json.loads(v)["ok"] is True,
            ),
            (
                {"op": "fmt", "src": base64.b64encode(xml_bytes).decode("ascii"), "to_xml": True},
                lambda v: json.loads(v)["ok"] is True and ESML_V3_NS in json.loads(v)["text"],
            ),
            (
                {"op": "run", "src": base64.b64encode(xml_bytes).decode("ascii"), "task": ""},
                lambda v: abs(json.loads(v)["observables"]["m.T [degC]"] - 230.68495116447133) < 1e-6,
            ),
        ]:
            req_f.write_text(json.dumps(op_payload), encoding="utf-8")
            proc = subprocess.run(
                [
                    sys.executable,
                    str(PYTHON_BRIDGE),
                    "--lib",
                    str(lib_path),
                    "--request-file",
                    str(req_f),
                    "--response-file",
                    str(resp_f),
                ],
                capture_output=True,
                text=True,
                encoding="utf-8",
            )
            assert proc.returncode == 0, proc.stderr
            env = json.loads(resp_f.read_text(encoding="utf-8"))
            assert env["ok"] is True and checker(env["value"]), env

    # 3. Python 桥：stdin 多行 JSONL 通道与 --self-test
    stdin_payload = "\n".join(
        [
            json.dumps({"op": "abi"}),
            json.dumps({"op": "version"}),
            json.dumps({"op": "props_tp", "prop": "rho", "fluid": "co2", "T": 300.0, "p": 101325.0}),
        ]
    ) + "\n"
    proc_stdin = subprocess.run(
        [sys.executable, str(PYTHON_BRIDGE), "--lib", str(lib_path)],
        input=stdin_payload,
        capture_output=True,
        text=True,
        encoding="utf-8",
    )
    assert proc_stdin.returncode == 0, proc_stdin.stderr
    stdin_lines = [json.loads(ln) for ln in proc_stdin.stdout.strip().splitlines()]
    assert len(stdin_lines) == 3 and stdin_lines[0]["value"] == 3 and stdin_lines[1]["value"].strip() == "3.0.1"
    assert abs(json.loads(stdin_lines[2]["value"])["value"] - 1.7966360962565737) < 1e-9

    proc_self = subprocess.run(
        [sys.executable, str(PYTHON_BRIDGE), "--lib", str(lib_path), "--self-test"],
        capture_output=True,
        text=True,
        encoding="utf-8",
    )
    assert proc_self.returncode == 0 and "[PASS]" in proc_self.stdout, proc_self.stdout + proc_self.stderr

    # 4. Julia 桥：静态结构核验 + 真实 julia 执行 tests/probe/bridge_test.jl
    jl_src = JULIA_BRIDGE.read_text(encoding="utf-8")
    assert "using Libdl" in jl_src and "using SHA" in jl_src and "using Downloads" in jl_src
    for sym in (
        "esml_public_abi_version",
        "esml_public_version",
        "esml_public_allowed_fluids",
        "esml_public_check",
        "esml_public_fmt",
        "esml_public_run",
        "esml_public_props_tp",
        "esml_public_props_tx",
        "esml_public_free_string",
    ):
        assert sym in jl_src, f"EsmlBridge.jl 缺少 C-ABI 符号 {sym}"
    for bfn in (
        "abi_bytes",
        "version_bytes",
        "fluids_bytes",
        "check_bytes",
        "fmt_bytes",
        "run_bytes",
        "props_tp_bytes",
        "props_tx_bytes",
        "sha256_file_bytes",
        "download_file_bytes",
    ):
        assert f"{bfn}(" in jl_src, f"EsmlBridge.jl 缺少 TyMLang 字节接口 {bfn}"

    julia_exe = shutil.which("julia")
    if julia_exe:
        env_jl = dict(os.environ)
        env_jl["ESML_PUBLIC_LIB"] = str(lib_path)
        proc_jl = subprocess.run(
            [julia_exe, str(JULIA_BRIDGE_TEST)],
            capture_output=True,
            text=True,
            encoding="utf-8",
            env=env_jl,
        )
        assert proc_jl.returncode == 0, f"julia bridge_test.jl 执行失败：\n{proc_jl.stdout}\n{proc_jl.stderr}"
        assert "[PASS]" in proc_jl.stdout and "112665.0434185" in proc_jl.stdout and "230.684951" in proc_jl.stdout, proc_jl.stdout


def main() -> int:
    tests = [
        test_01_matlab_static_syntax_and_blocks,
        test_02_lura_method_inventory_and_safety,
        test_03_c_abi_header_and_runtime_so_integrity,
        test_04_esml_server_url_isolation_and_runtime_naming,
        test_05_infer_type_units_against_real_runtime,
        test_06_13_layer_esml_spec_parity_and_real_execution,
        test_07_ex10_library_load_consistency_and_real_run,
        test_08_branding_forbidden_terms_and_chinese_docs,
        test_09_python_and_julia_bridges_real_execution,
    ]
    print("=== Ai4Energy Lura.m 静态完整性与 API 对齐自动核验 ===")
    for fn in tests:
        fn()
        print(f"  [PASS] {fn.__name__}: {fn.__doc__}")
    print(f"=== 全部 {len(tests)}/{len(tests)} 项核验全部通过 ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
