%% Ai4Energy Lura.m 示例 3：一行切换 remote=true，直连远端 ESML_SERVER_URL 旗舰集群求解
% 说明：ESML_SERVER_URL 仅用于远端 /v1/jobs 求解，不参与运行库或标准库下载。

addpath(fileparts(fileparts(mfilename('fullpath'))));

% 运行前请先设置环境变量 ESML_SERVER_URL（或通过 'host' / 'api_key' 参数显式传入）
% setenv('ESML_SERVER_URL', 'https://solve.ai4energy.cn');
% setenv('ESML_API_KEY', '<你的访问令牌>');

% 1. 构建带物理单位（MPa / kPa）的压力降稳态模型
m = Lura('ScaleUpDemo', 'remote', true);
m.Param('P_in', 1.2, 'MPa');
m.Param('dP', 150.0, 'kPa');
m.Var('P_out', 1.0, 'unit', 'MPa', 'lb', 0.0);
m.Equation('P_out = P_in - dP');

% 2. 查看生成的标准 ESML v3.0.1 源码并提交远端 /v1/jobs 求解
disp(m.to_esml());
sol = m.solve();
assert(isfield(sol, 'ok') && sol.ok, '远端 ESML 求解未收敛');
disp(sol.observables);
