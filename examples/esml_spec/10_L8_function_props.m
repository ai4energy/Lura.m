%% Ai4Energy Lura.m · esml-language 对照 · L8-function
% 主题：内置 6 工质热物性单相/两相查表（props / props_tx 含三相点护栏）及 props_expr 符号温度反算。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 校验 6 种内置参考工质并查询水/超临界 CO2 单相热物性（支持位置参与名值对双模）
fluids = Lura.allowed_fluids();
assert(numel(fluids) == 6, '内置参考工质数量应为 6');
h_water = Lura.props('h', 'water', 373.15, 101325.0);
rho_co2 = Lura.props('rho', 'co2', 'T', 320.0, 'p', 8.0e6);
assert(h_water > 400e3, '水蒸气比焓校验失败');
assert(rho_co2 > 150.0, '超临界 CO2 密度校验失败');

% 2. 两相饱和区干度查表：支持 Lura.props_tx 与 Lura.props(..., 'T', ..., 'x', ...) 双入口
h_wet = Lura.props_tx('h', 'water', 373.15, 0.5);
h_wet_kv = Lura.props('h', 'water', 'T', 373.15, 'x', 0.5);
assert(h_wet > 1.0e6 && h_wet < h_water, '两相区湿蒸汽比焓校验失败');
assert(abs(h_wet - h_wet_kv) < 1e-6, 'props_tx 与 props(''T'',...,''x'',...) 结果应完全一致');

% 3. 使用 Lura.props_expr 拼装规范符号物性表达式并在 ESML 方程中反算温度
m = Lura('InverseTemp', 'remote', false);
m.Param('p', 1.0e6);
m.Param('h_target', 3.0e6);
m.Var('T_sol', 550.0, 'lb', 460.0, 'ub', 800.0);
hExpr = Lura.props_expr('h', 'water', 'T', 'T_sol', 'p', 'p');
m.Equation([hExpr ' = h_target']);
sol = m.solve();
T_sol = sol.values.T_sol;
assert(T_sol > 540.0 && T_sol < 560.0, '物性符号反算温度超出预期范围');

fprintf('[10_L8_function_props] water h = %.2f kJ/kg | wet h(x=0.5) = %.2f kJ/kg | CO2 rho = %.2f kg/m3 | T_inv = %.2f K\n', ...
    h_water / 1e3, h_wet / 1e3, rho_co2, T_sol);
