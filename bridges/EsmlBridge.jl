"""
EsmlBridge.jl —— Ai4Energy Lura.m 面向 MWORKS.Syslab (TyMLang) 的零依赖 ESML C-ABI 桥。

维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）
依赖边界：仅使用 Julia 标准库 Libdl、SHA 与 Downloads，无任何第三方包依赖。

设计说明：
- MWORKS.Syslab (TyMLang) 不提供 loadlibrary / calllib，但原生支持 jeval / jcall 调用 Julia。
- Lura.m 在 ESML_BACKEND=syslab（或自动探测命中 jeval/jcall）时，通过 jeval 加载本模块，
  并调用 *_bytes 字节缓冲接口（M uint8 <-> Julia Vector{UInt8}）完成全量 UTF-8 双向无损通信。
- 本桥接层与 MATLAB loadlibrary/calllib 路径完全解耦，共同对接同一官方预编译社区运行库：
  * Linux x86_64 : libesml-3.0.1-20270102-linux-x86_64.so
  * Windows x86_64: esml-3.0.1-20270102-windows-x86_64.dll
"""
module EsmlBridge

using Libdl
using SHA
using Downloads

const RUNTIME_FILENAME_LINUX = "libesml-3.0.1-20270102-linux-x86_64.so"
const RUNTIME_FILENAME_WIN = "esml-3.0.1-20270102-windows-x86_64.dll"
const LEGACY_FILENAME_LINUX = "libesml_public.so"
const LEGACY_FILENAME_WIN = "esml_public.dll"

const LIB_HANDLE = Ref{Ptr{Cvoid}}(C_NULL)
const LIB_PATH = Ref{String}("")

function _platform_filenames()
    if Sys.iswindows()
        return (RUNTIME_FILENAME_WIN, LEGACY_FILENAME_WIN)
    elseif Sys.islinux()
        return (RUNTIME_FILENAME_LINUX, LEGACY_FILENAME_LINUX)
    else
        error("Lura:UnsupportedPlatform: 当前平台暂无预编译社区运行库，请设置 ESML_PUBLIC_LIB 或使用 remote=true。")
    end
end

function resolve_libpath(path::AbstractString = "")
    explicit = String(strip(String(path)))
    if !isempty(explicit)
        return explicit
    end
    for name in ("ESML_PUBLIC_LIB", "ESML_LIB")
        v = strip(get(ENV, name, ""))
        isempty(v) || return String(v)
    end
    names = _platform_filenames()
    repo_root = normpath(joinpath(@__DIR__, ".."))
    cache_env = strip(get(ENV, "ESML_CACHE_DIR", ""))
    cache_dir = isempty(cache_env) ? joinpath(homedir(), ".cache", "esml") : String(cache_env)
    for fname in names
        for cand in (joinpath(repo_root, "deps", fname), joinpath(cache_dir, fname))
            isfile(cand) && return cand
        end
    end
    return joinpath(cache_dir, names[1])
end

default_libpath() = resolve_libpath("")

function unloadlib()
    if LIB_HANDLE[] != C_NULL
        dlclose(LIB_HANDLE[])
        LIB_HANDLE[] = C_NULL
        LIB_PATH[] = ""
    end
    return nothing
end

function ensurelib(path::AbstractString = "")
    target = resolve_libpath(path)
    if LIB_HANDLE[] != C_NULL && (isempty(strip(String(path))) || LIB_PATH[] == target)
        return LIB_HANDLE[]
    end
    isfile(target) || error("Lura:LibNotFound: 未找到 ESML 社区运行库：$target（请先执行 Lura.install_runtime() 或设置 ESML_PUBLIC_LIB）")
    if LIB_HANDLE[] != C_NULL
        unloadlib()
    end
    h = dlopen(target)
    LIB_HANDLE[] = h
    LIB_PATH[] = target
    return h
end

sym(name::AbstractString) = dlsym(ensurelib(), name)

function _take(ptr::Ptr{UInt8})
    if ptr == C_NULL
        return ""
    end
    s = unsafe_string(ptr)
    ccall(sym("esml_public_free_string"), Cvoid, (Ptr{UInt8},), ptr)
    return s
end

_bytes(s::AbstractString) = Vector{UInt8}(codeunits(String(s)))
_bytes(v::AbstractVector{UInt8}) = Vector{UInt8}(v)

function _buf(data)
    b = _bytes(data)
    if isempty(b)
        return (UInt8[0], Csize_t(0))
    end
    return (b, Csize_t(length(b)))
end

abi_version() = ccall(sym("esml_public_abi_version"), UInt32, ())
version() = _take(ccall(sym("esml_public_version"), Ptr{UInt8}, ()))
allowed_fluids() = _take(ccall(sym("esml_public_allowed_fluids"), Ptr{UInt8}, ()))

function check(src)
    sb, slen = _buf(src)
    ptr = ccall(sym("esml_public_check"), Ptr{UInt8}, (Ptr{UInt8}, Csize_t), sb, slen)
    return _take(ptr)
end

function fmt(src, to_xml::Bool = false)
    sb, slen = _buf(src)
    ptr = ccall(sym("esml_public_fmt"), Ptr{UInt8}, (Ptr{UInt8}, Csize_t, Int32), sb, slen, Int32(to_xml))
    return _take(ptr)
end

function run(src, task::AbstractString = "")
    sb, slen = _buf(src)
    tb, tlen = _buf(task)
    ptr = ccall(sym("esml_public_run"), Ptr{UInt8},
                (Ptr{UInt8}, Csize_t, Ptr{UInt8}, Csize_t),
                sb, slen, tb, tlen)
    return _take(ptr)
end

function props_tp(prop::AbstractString, fluid::AbstractString, T::Real, p::Real)
    pb, plen = _buf(prop)
    fb, flen = _buf(fluid)
    ptr = ccall(sym("esml_public_props_tp"), Ptr{UInt8},
                (Ptr{UInt8}, Csize_t, Ptr{UInt8}, Csize_t, Cdouble, Cdouble),
                pb, plen, fb, flen, Float64(T), Float64(p))
    return _take(ptr)
end

function props_tx(prop::AbstractString, fluid::AbstractString, T::Real, x::Real)
    pb, plen = _buf(prop)
    fb, flen = _buf(fluid)
    ptr = ccall(sym("esml_public_props_tx"), Ptr{UInt8},
                (Ptr{UInt8}, Csize_t, Ptr{UInt8}, Csize_t, Cdouble, Cdouble),
                pb, plen, fb, flen, Float64(T), Float64(x))
    return _take(ptr)
end

function sha256_file(path::AbstractString)
    return open(String(path), "r") do io
        bytes2hex(sha256(io))
    end
end

function download_file(url::AbstractString, out_path::AbstractString)
    u = String(strip(String(url)))
    dst = String(strip(String(out_path)))
    isempty(u) && error("Lura:DownloadFailed: 下载地址不可为空")
    isempty(dst) && error("Lura:DownloadFailed: 目标文件路径不可为空")
    parent = dirname(dst)
    if !isempty(parent) && !isdir(parent)
        mkpath(parent)
    end
    Downloads.download(u, dst)
    isfile(dst) || error("Lura:DownloadFailed: 下载完成后未找到目标文件：$dst")
    return dst
end

# ---- 供 TyMLang 的 Julia(o,'Vector{UInt8}') / fromJulia(jv,'uint8') 直接交互的字节接口 ----
# 类型映射：M uint8 <-> Julia Vector{UInt8}；返回 Vector{UInt8} 后由 M 侧 UTF-8 解码，无损保留中文诊断。
_ret(s::AbstractString) = Vector{UInt8}(codeunits(String(s)))

function ensurelib_bytes(path::Vector{UInt8} = UInt8[])
    ensurelib(String(copy(path)))
    return _ret("ok")
end

abi_bytes() = _ret(string(abi_version()))
version_bytes() = _ret(version())
fluids_bytes() = _ret(allowed_fluids())
check_bytes(src::Vector{UInt8}) = _ret(check(String(copy(src))))
fmt_bytes(src::Vector{UInt8}, to_xml::Bool = false) = _ret(fmt(String(copy(src)), to_xml))
run_bytes(src::Vector{UInt8}, task::Vector{UInt8} = UInt8[]) = _ret(run(String(copy(src)), String(copy(task))))
props_tp_bytes(prop::Vector{UInt8}, fluid::Vector{UInt8}, T::Float64, p::Float64) =
    _ret(props_tp(String(copy(prop)), String(copy(fluid)), T, p))
props_tx_bytes(prop::Vector{UInt8}, fluid::Vector{UInt8}, T::Float64, x::Float64) =
    _ret(props_tx(String(copy(prop)), String(copy(fluid)), T, x))
sha256_file_bytes(path::Vector{UInt8}) = _ret(sha256_file(String(copy(path))))
download_file_bytes(url_bytes::Vector{UInt8}, out_path_bytes::Vector{UInt8}) =
    _ret(download_file(String(copy(url_bytes)), String(copy(out_path_bytes))))

end # module
