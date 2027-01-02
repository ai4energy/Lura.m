"""
Ai4Energy Lura.m — EsmlBridge.jl 跨平台端到端实跑验证脚本。

维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）

用法：
  julia tests/probe/bridge_test.jl
  ESML_PUBLIC_LIB=/path/to/libesml-3.0.1-20270102-linux-x86_64.so julia tests/probe/bridge_test.jl
"""

include(joinpath(@__DIR__, "..", "..", "bridges", "EsmlBridge.jl"))
using .EsmlBridge
using Sockets

const EXPECTED_SHA_LINUX = "c6cf3c04db3ba6052f267d02596720ff2e9ebe8c8e46f0c5a9a72b4b3d4f7e33"
const EXPECTED_SHA_WIN = "46f88bb30874206f358261668152b86a2c918cd0042a65b2c3532141acbb6741"

libpath = EsmlBridge.resolve_libpath()
println("libpath         = ", libpath)
EsmlBridge.ensurelib(libpath)

abi = EsmlBridge.abi_version()
ver = strip(EsmlBridge.version())
fluids = EsmlBridge.allowed_fluids()
println("abi_version     = ", abi)
println("version         = ", ver)
println("allowed_fluids  = ", fluids)
@assert abi == UInt32(3) "预期 ABI 版本 3，实得 $abi"
@assert ver == "3.0.1" "预期内核版本 3.0.1，实得 $ver"
@assert occursin("water", fluids) && occursin("co2", fluids) && occursin("ch4", fluids)

h_water = EsmlBridge.props_tp("h", "water", 300.0, 101325.0)
rho_co2 = EsmlBridge.props_tp("rho", "co2", 300.0, 101325.0)
h_tx = EsmlBridge.props_tx("h", "water", 373.15, 0.5)
println("props_tp h/water/300K/1atm     = ", h_water)
println("props_tp rho/co2/300K/1atm     = ", rho_co2)
println("props_tx h/water/373.15K/x=0.5 = ", h_tx)
@assert occursin("\"ok\":true", h_water) && occursin("112665.0434185", h_water)
@assert occursin("\"ok\":true", rho_co2) && occursin("1.796636", rho_co2)
@assert occursin("\"ok\":true", h_tx)

sha_hex = lowercase(EsmlBridge.sha256_file(libpath))
println("sha256_file     = ", sha_hex)
@assert length(sha_hex) == 64
if Sys.islinux()
    @assert sha_hex == EXPECTED_SHA_LINUX "Linux 运行库 SHA-256 不匹配：$sha_hex"
elseif Sys.iswindows()
    @assert sha_hex == EXPECTED_SHA_WIN "Windows 运行库 SHA-256 不匹配：$sha_hex"
end

src = """
esml Tiny version "3.0.1"

model TinyModel {
  param a : Real = 2.0
  var x : Real init 1.0
  eq e1 : x = a + 1.0
}

system S {
  inst m : TinyModel
}

task t : steady (system=S) {
  obs m.x
}
"""
chk_tiny = EsmlBridge.check(src)
fmt_xml = EsmlBridge.fmt(src, true)
run_tiny = EsmlBridge.run(src, "")
println("check tiny      = ", chk_tiny)
println("fmt tiny xml    = ", first(fmt_xml, 160))
println("run tiny        = ", run_tiny)
@assert occursin("\"ok\":true", chk_tiny)
@assert occursin("\"ok\":true", fmt_xml) && occursin("https://www.ai4energy.cn/esml/v3", fmt_xml)
@assert occursin("\"ok\":true", run_tiny) && occursin("\"m.x\":3.0", run_tiny)

xml_path = joinpath(@__DIR__, "model.xml")
if isfile(xml_path)
    xml_src = read(xml_path, String)
    chk_xml = EsmlBridge.check(xml_src)
    run_xml = EsmlBridge.run(xml_src, "")
    println("check model.xml = ", chk_xml)
    println("run model.xml   = ", run_xml)
    @assert occursin("\"ok\":true", chk_xml)
    @assert occursin("\"ok\":true", run_xml) && occursin("230.684951", run_xml)
end

# 校验 TyMLang 字节缓冲接口（*_bytes）往返一致性
@assert String(EsmlBridge.abi_bytes()) == "3"
@assert strip(String(EsmlBridge.version_bytes())) == "3.0.1"
@assert String(EsmlBridge.fluids_bytes()) == fluids
@assert String(EsmlBridge.check_bytes(Vector{UInt8}(codeunits(src)))) == chk_tiny
@assert String(EsmlBridge.fmt_bytes(Vector{UInt8}(codeunits(src)), true)) == fmt_xml
@assert String(EsmlBridge.run_bytes(Vector{UInt8}(codeunits(src)), UInt8[])) == run_tiny
@assert String(EsmlBridge.props_tp_bytes(Vector{UInt8}(codeunits("h")), Vector{UInt8}(codeunits("water")), 300.0, 101325.0)) == h_water
@assert String(EsmlBridge.props_tx_bytes(Vector{UInt8}(codeunits("h")), Vector{UInt8}(codeunits("water")), 373.15, 0.5)) == h_tx
@assert lowercase(String(EsmlBridge.sha256_file_bytes(Vector{UInt8}(codeunits(libpath))))) == sha_hex

# 校验基于 Julia 标准库 Downloads 的 download_file / download_file_bytes（本机回环 HTTP，零外网依赖）
mktempdir() do tmpdir
    payload = "Ai4Energy ESML v3.0.1 Syslab Downloads Bridge OK\n"
    server = listen(IPv4(127, 0, 0, 1), 0)
    _, port = getsockname(server)
    srv_task = @async begin
        for _ in 1:2
            sock = accept(server)
            try
                # 读取 HTTP 请求头直至空行
                while isopen(sock)
                    line = readline(sock)
                    isempty(line) && break
                end
                resp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: $(ncodeunits(payload))\r\nConnection: close\r\n\r\n" * payload
                write(sock, resp)
            finally
                close(sock)
            end
        end
    end
    try
        url = "http://127.0.0.1:$(port)/probe.txt"
        out1 = joinpath(tmpdir, "sub", "dl1.txt")
        out2 = joinpath(tmpdir, "dl2.txt")
        withenv(
            "http_proxy" => nothing, "https_proxy" => nothing,
            "HTTP_PROXY" => nothing, "HTTPS_PROXY" => nothing,
            "all_proxy" => nothing, "ALL_PROXY" => nothing,
        ) do
            ret1 = EsmlBridge.download_file(url, out1)
            @assert ret1 == out1 && isfile(out1) && read(out1, String) == payload
            ret2 = String(EsmlBridge.download_file_bytes(
                Vector{UInt8}(codeunits(url)),
                Vector{UInt8}(codeunits(out2)),
            ))
            @assert ret2 == out2 && isfile(out2) && read(out2, String) == payload
        end
        wait(srv_task)
    finally
        close(server)
    end
end

println("[PASS] EsmlBridge.jl 全部接口、字节通道与下载通道校验通过。")
