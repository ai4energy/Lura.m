function mworks_probe()
% Ai4Energy Lura.m 跨运行时兼容性探针（MATLAB / MWORKS.Syslab TyMLang / GNU Octave 11+）
% 维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）
%
% 用法：在仓库根目录或 tests/probe/ 目录运行：
%       mworks_probe
% 结果：每项输出 [PASS] / [FAIL] 与关键信息，用于定位各 M 语言运行时兼容性能力与激活后端。

here = fileparts(mfilename('fullpath'));
if ~isempty(here)
    addpath(here);
    repoRoot = fileparts(fileparts(here));
    if isfile(fullfile(repoRoot, 'Lura.m'))
        addpath(repoRoot);
    end
end
if isempty(which('Lura'))
    addpath(pwd);
end

fprintf('=== Ai4Energy Lura.m 跨运行时兼容性探针 ===\n');
try
    fprintf('version : %s\n', version());
catch e
    fprintf('version : <error %s>\n', e.message);
end
try
    fprintf('computer: %s\n', computer('arch'));
catch
end
isMacFlag = (exist('ismac', 'builtin') > 0 || exist('ismac', 'file') > 0) && ismac();
fprintf('ispc=%d isunix=%d ismac=%d\n', ispc(), isunix(), isMacFlag);

names = {'loadlibrary','calllib','libisloaded','unloadlibrary', ...
         'webread','webwrite','websave','urlwrite','weboptions', ...
         'jsondecode','jsonencode', ...
         'inputParser','parse', ...
         'containers.Map','isKey', ...
         'jeval','jcall','Julia','fromJulia','jinterp', ...
         'getenv','startsWith','endsWith','contains','isstring', ...
         'strsplit','splitlines','regexprep','isfile','fullfile', ...
         'movefile','rmdir','tempname','hash'};
fprintf('\n--- exist(name) ---\n');
for k = 1:numel(names)
    try
        fprintf('%-16s : %d\n', names{k}, exist(names{k}) > 0);
    catch e
        fprintf('%-16s : exist error (%s)\n', names{k}, e.message);
    end
end

fprintf('\n--- 语言 / 运行时能力 ---\n');
probe_check('classdef 静态方法 ProbeClass.hello', @() ProbeClass.hello());
probe_check('classdef 实例方法 doubleIt', @() doubleIt_probe());
probe_check('containers.Map', @() map_probe());
probe_check('inputParser + addParameter', @() inputparser_probe());
probe_check('anonymous function @(x) x+1', @() anon_probe());
probe_check('jsondecode/jsonencode', @() json_probe());
probe_check('weboptions', @() weboptions('Timeout', 20));
probe_check('java.lang.System.getProperty', @() java.lang.System.getProperty('user.home'));
probe_check('java.security.MessageDigest SHA-256', @() md_probe());
probe_check('jeval(''1 + 1'')', @() fromJulia(jeval('1 + 1'), 'double'));
probe_check('jcall(''sort'', Julia([2 1 3]))', @() sort_probe());
probe_check('jeval + ccall（Julia 侧 Libdl 是否可用）', @() ccall_probe());
probe_check('getenv(''USERPROFILE''/''HOME'')', @() getenv_probe());

fprintf('\n--- Lura.m 本体与薄 FFI 适配层 ---\n');
fprintf('which(''Lura'') = %s\n', which('Lura'));
probe_check('Lura.resolve_backend', @() Lura.resolve_backend());
probe_check('Lura.runtime_cache_dir', @() Lura.runtime_cache_dir());
probe_check('Lura.sha256_file(mworks_probe.m)', @() Lura.sha256_file([mfilename('fullpath') '.m']));
probe_check('Lura.install_runtime', @() lura_install());
probe_check('Lura.abi_version', @() Lura.abi_version());
probe_check('Lura.engine_version', @() Lura.engine_version());
probe_check('Lura.allowed_fluids', @() Lura.allowed_fluids());
probe_check('Lura.props h water 373.15K 1atm', @() Lura.props('h', 'water', 373.15, 101325.0));
probe_check('Lura.props_tx h water 373.15K x=0.5', @() Lura.props_tx('h', 'water', 373.15, 0.5));
probe_check('Lura 最小模型 solve', @() lura_model_probe());
probe_check('Lura 最小模型 to_xml', @() lura_xml_probe());
fprintf('=== 探针结束 ===\n');
end

function probe_check(label, fn)
try
    val = fn();
    if ischar(val)
        fprintf('  [PASS] %-42s => %s\n', label, val);
    elseif isnumeric(val) || islogical(val)
        if isscalar(val)
            fprintf('  [PASS] %-42s => %g\n', label, double(val));
        else
            fprintf('  [PASS] %-42s => [%d elements]\n', label, numel(val));
        end
    elseif iscell(val)
        fprintf('  [PASS] %-42s => {cell %d}\n', label, numel(val));
    elseif isstruct(val)
        fprintf('  [PASS] %-42s => struct\n', label);
    else
        fprintf('  [PASS] %-42s => <%s>\n', label, class(val));
    end
catch e
    fprintf('  [FAIL] %-42s => %s\n', label, e.message);
end
end

function out = doubleIt_probe()
o = ProbeClass(21);
out = o.doubleIt();
end

function out = map_probe()
m = containers.Map('KeyType', 'char', 'ValueType', 'double');
m('a') = 1;
out = m('a');
end

function out = inputparser_probe()
p = inputParser;
addParameter(p, 'alpha', 1.0, @(x) isnumeric(x));
addParameter(p, 'beta', 'x', @(x) ischar(x) || isstring(x));
parse(p, 'alpha', 2.0);
out = p.Results.alpha;
end

function out = anon_probe()
f = @(x) x + 1;
out = f(2);
end

function out = json_probe()
s = jsonencode(struct('a', 1));
out = jsondecode(s).a;
end

function out = md_probe()
md = java.security.MessageDigest.getInstance('SHA-256');
out = char(md.getAlgorithm());
end

function out = sort_probe()
A = Julia([2 1 3], 'Vector{Int}');
out = fromJulia(jcall('-return', 'double', 'sort', A), 'double');
end

function out = ccall_probe()
code = 'using Libdl; p = ccall(:jl_gc_total_bytes, UInt64, ()); p > 0';
out = fromJulia(jeval(code), 'logical');
end

function out = getenv_probe()
out = [getenv('USERPROFILE') '|' getenv('HOME')];
end

function out = lura_install()
out = Lura.install_runtime();
end

function out = lura_model_probe()
m = Lura('HeaterBalance', 'remote', false);
m.Param('T_in', 300.0);
m.Param('dT', 25.0);
m.Var('T_out', 300.0);
m.Equation('T_out = T_in + dT');
chk = m.check();
assert(isfield(chk, 'ok') && chk.ok, 'HeaterBalance 预检未通过');
sol = m.solve();
out = sol.values.T_out;
end

function out = lura_xml_probe()
m = Lura('HeaterBalance', 'remote', false);
m.Param('T_in', 300.0);
m.Param('dT', 25.0);
m.Var('T_out', 300.0);
m.Equation('T_out = T_in + dT');
xml = m.to_xml();
assert(~isempty(strfind(xml, Lura.EsmlXmlNamespace)), 'XML 缺少官方命名空间'); %#ok<STREMP>
out = numel(xml);
end
