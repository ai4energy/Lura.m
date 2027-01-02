%% Ai4Energy Lura.m · esml-language 对照 · T-tasks
% 主题：单物理模型显式挂载多任务（m.Task 支持 obs/solver/time_unit 选项）并按任务名指定求解。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 定义基础物理模型并显式挂载带 obs 过滤与 solver 选项的 design_point 稳态任务
m = Lura('MultiTaskSpec', 'remote', false);
m.Param('T_in', 300.0);
m.Param('dT', 45.0);
m.Var('T_out', 300.0);
m.Equation('T_out = T_in + dT');
m.Task('design_point', 'steady', 'obs', {'T_out'}, 'solver', 'auto');

% 2. 指定任务名执行并核验 ESML 源码中的任务块声明与结果
sol = m.solve('design_point');
assert(sol.ok && abs(sol.values.T_out - 345.0) < 1e-6, '指定任务求解结果偏差超出容差');
esmlSrc = m.to_esml();
assert(~isempty(strfind(esmlSrc, 'task design_point : steady (system=S)')), 'ESML 源码缺少显式任务块');
assert(~isempty(strfind(esmlSrc, 'solver auto')), 'ESML 任务块缺少 solver 声明');
fprintf('[12_T_tasks_multi] solve(''design_point'') -> T_out = %.2f K\n', sol.values.T_out);
