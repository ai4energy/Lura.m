%% Ai4Energy Lura.m · esml-language 对照 · L9-method-schedule
% 主题：求解前 m.check() 语法与自由度预检、约束非线性求解及结果核验。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 构建带上下界的非线性方程求解模型
m = Lura('ScheduleCheck', 'remote', false);
m.Param('a', 5.0);
m.Var('x', 4.0, 'lb', 0.5, 'ub', 10.0);
m.Equation('x^2 = a * x');

% 2. 求解前执行 m.check() 预检，再执行本地求解并核验结果
chk = m.check();
assert(isfield(chk, 'ok') && chk.ok, 'L9-method-schedule 模型预检失败');
sol = m.solve();
assert(sol.ok && abs(sol.observables.m_x - 5.0) < 1e-5, '方程求解结果偏差超出容差');
fprintf('[11_L9_method_schedule] check.ok = %d | x = %.4f | ok = %d\n', chk.ok, sol.observables.m_x, sol.ok);
