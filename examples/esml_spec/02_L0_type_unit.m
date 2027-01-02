%% Ai4Energy Lura.m · esml-language 对照 · L0-type-unit
% 主题：物理类型自动推导、MPa/kPa 自动 SI 换算、带量纲下界约束校验与 sol.values 直读。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 声明跨单位压力参数（MPa 与 kPa）及带下界约束的压力变量
m = Lura('UnitConvertDemo', 'remote', false);
m.Param('P_in', 1.2, 'MPa');
m.Param('dP', 150.0, 'kPa');
m.Var('P_out', 1.0, 'unit', 'MPa', 'lb', 0.0);
m.Equation('P_out = P_in - dP');

% 2. 校验物理类型推导与工程单位别名规范化（含 MassFlow 与 degC）
assert(strcmp(Lura.infer_type('MPa'), 'Pressure'), 'MPa 应推导为 Pressure');
assert(strcmp(Lura.infer_type('kg/s'), 'MassFlow'), 'kg/s 应推导为 MassFlow');
assert(strcmp(Lura.normalize_unit('°C'), 'degC'), '°C 应自动规范化为 degC');

% 3. 预检并执行本地求解（1.2 MPa - 150 kPa = 1.05 MPa），直接读取清洗后的 sol.values.P_out
chk = m.check();
assert(isfield(chk, 'ok') && chk.ok, 'L0-type-unit 量纲预检失败');
sol = m.solve();
assert(isfield(sol, 'values') && isfield(sol.values, 'P_out'), '清洗结果 sol.values 缺少 P_out 字段');
P_out = sol.values.P_out;
assert(abs(P_out - 1.05) < 1e-6, '跨单位压力换算结果超出容差');
fprintf('[02_L0_type_unit] 1.2 MPa - 150 kPa = %.4f MPa (backend=%s)\n', P_out, sol.backend);
