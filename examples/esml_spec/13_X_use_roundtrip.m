%% Ai4Energy Lura.m · esml-language 对照 · X-use
% 主题：ESML v3.0.1 规范 XML 导出、直接运行 XML 与回转 ESML-T 运行的双向文档复用闭环。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 构建源模型并导出规范 ESML v3.0.1 XML
m = Lura('ReuseDemo', 'remote', false);
m.Param('k', 3.0);
m.Var('x', 1.0);
m.Equation('x = 2.0 * k + 1.0');

xml = m.to_xml();
assert(~isempty(strfind(xml, 'xmlns="https://www.ai4energy.cn/esml/v3"')), 'XML 缺少官方命名空间');

% 2. 校验 XML 直接执行与 XML -> ESML-T 逆向回转执行的严格数值一致（x = 7.0）
res_xml = Lura.run_esml(xml);
esml_back = Lura.fmt_esml(xml, false);
res_esml = Lura.run_esml(esml_back);
assert(abs(res_xml.observables.m_x - 7.0) < 1e-6, 'XML 直接运行结果偏差超出容差');
assert(abs(res_esml.observables.m_x - 7.0) < 1e-6, 'XML 回转 ESML-T 运行结果偏差超出容差');
fprintf('[13_X_use_roundtrip] XML <-> ESML-T roundtrip x = %.2f OK\n', res_esml.observables.m_x);
