%% Ai4Energy Lura.m 示例 10：标准组件库检索、加载、三态导出与双后端自动求解
% 维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）
%
% 前置准备：
%   1) 在线环境可先执行 Lura.library_fetch('3.0.1') 下载官方开源社区标准库；
%   2) 离线环境可设置 setenv('ESML_LIBRARY_PATH', '<esml-libraries 根目录>')；
%   3) 首次运行本地内核时若未安装社区运行库，请先执行 Lura.install_runtime()。

addpath(fileparts(fileparts(mfilename('fullpath'))));

fprintf('=== Ai4Energy ESML v3.0.1 标准组件库加载与实跑示例 ===\n');

% 1. 按中文关键词、学科与分级检索开源社区组件目录
targetId = '06-buildings-hvac/hvac/electric-eir:ElectricEirChiller';
hits = Lura.library_search('冷水机组', 'discipline', 'hvac', 'tier', 'community');
assert(~isempty(hits), '未检索到匹配的冷水机组组件');
assert(any(cellfun(@(h) strcmp(h.component_id, targetId), hits)), ...
    '检索结果中未包含预期组件 %s', targetId);
fprintf('检索命中 %d 个组件，首项：%s（%s）\n', numel(hits), hits{1}.component_id, hits{1}.display_name);

% 2. 按 component_id 加载标准库组件（聚合 ESML 真源、3NF v2 视觉绑定、参数范围与任务清单）
comp = Lura.library_load(targetId);
assert(~isempty(comp.document), '组件缺少 ESML 真源文档');
assert(isstruct(comp.visual) && isfield(comp.visual, 'icon_key') && strcmp(comp.visual.icon_key, 'CoolingCoil'), ...
    '3NF v2 视觉绑定 icon_key 与预期不符');
assert(numel(comp.params) >= 3, '组件参数元数据数量不足');
assert(any(cellfun(@(t) strcmp(t.name, 'verify_steady'), comp.tasks)), ...
    '组件任务清单缺少 verify_steady 基准任务');
fprintf('已加载组件：%s | 域=%s | 变量数=%d | 参数数=%d | 任务数=%d\n', ...
    comp.component_id, comp.domain, comp.variables, numel(comp.params), numel(comp.tasks));

% 3. 校验运行库 SHA-256 指纹并对组件源码执行语法、类型与量纲预检
chk = Lura.library_check(comp);
assert(isfield(chk, 'ok') && chk.ok, '标准库组件语法与量纲校验失败');

% 4. 按 backend='auto' 自动路由至本地社区运行库求解稳态基准任务
sol = Lura.library_run(comp, 'verify_steady', 'auto');
assert(isfield(sol, 'ok') && sol.ok, '标准库组件稳态求解失败');
assert(isfield(sol, 'backend') && strcmp(sol.backend, 'local'), '社区组件应自动路由至本地运行库');
obs = sol.observables;
assert(isfield(obs, 'chiller_cap_ft'), '求解观测量缺少 chiller_cap_ft');
capFt = obs.chiller_cap_ft;
assert(abs(capFt - 1.000136622666169) < 1e-9, 'chiller.cap_ft 数值偏差超出容差 1e-9');
fprintf('求解收敛：chiller.cap_ft = %.15f', capFt);
if isfield(obs, 'chiller_cop_oper')
    assert(abs(obs.chiller_cop_oper - 5.599204361249919) < 1e-6, 'chiller.cop_oper 数值偏差超出容差');
    fprintf(' | chiller.cop_oper = %.6f', obs.chiller_cop_oper);
end
fprintf('\n');

% 5. 三态文档导出核验（规范 ESML-T 与规范 XML；.esmlx 商业加密占位接口拒绝明文导出）
esmlText = Lura.library_to_esml(comp);
xmlText = Lura.library_to_xml(comp);
assert(~isempty(strfind(esmlText, 'model ElectricEirChiller')), 'ESML-T 导出缺少主模型声明');
assert(~isempty(strfind(xmlText, 'xmlns="https://www.ai4energy.cn/esml/v3"')), 'XML 导出缺少官方命名空间');

fprintf('Ai4Energy Lura.m 标准库检索、加载、三态导出与本地实跑验证全部通过。\n');
