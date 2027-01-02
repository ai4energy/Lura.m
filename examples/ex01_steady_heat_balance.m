%% Ai4Energy Lura.m 示例 1：稳态热平衡求解与标准 ESML v3.0.1 XML 导出
% 说明：在本地模式（remote=false）下调用社区运行库完成语法预检、稳态求解与 XML 导出。

addpath(fileparts(fileparts(mfilename('fullpath'))));

% 1. 构建稳态加热器热平衡模型
m = Lura('HeaterBalance', 'remote', false);
m.Param('T_in', 300.0);
m.Param('dT', 25.0);
m.Var('T_out', 300.0);
m.Equation('T_out = T_in + dT');

% 2. 求解前执行语法、类型与量纲预检
chk = m.check();
assert(isfield(chk, 'ok') && chk.ok, 'HeaterBalance 语法预检未通过');

% 3. 本地毫秒级稳态求解并核验结果
sol = m.solve();
assert(isfield(sol, 'ok') && sol.ok, 'HeaterBalance 稳态求解失败');
assert(abs(sol.observables.m_T_out - 325.0) < 1e-6, '出口温度数值偏差超出容差');
fprintf('出口温度 T_out = %.2f K\n', sol.observables.m_T_out);

% 4. 导出带官方命名空间的规范 ESML v3.0.1 XML
xml = m.to_xml();
assert(~isempty(strfind(xml, 'xmlns="https://www.ai4energy.cn/esml/v3"')), 'XML 缺少官方命名空间');
disp(xml);
