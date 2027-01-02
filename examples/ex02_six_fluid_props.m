%% Ai4Energy Lura.m 示例 2：调用 ESML 内置 6 工质高精度热物性（单相 TP 与两相 TX）
% 说明：演示 Lura.allowed_fluids / Lura.props / Lura.props_tx 并绘制等压比焓曲线。

addpath(fileparts(fileparts(mfilename('fullpath'))));

% 1. 查询社区运行库内置支持的 6 种参考工质清单
fluids = Lura.allowed_fluids();
assert(numel(fluids) == 6, '内置参考工质清单应包含 6 种工质');
fprintf('内置 6 种参考工质：%s\n', strjoin(fluids, ', '));

% 2. 单相 (T, p) 等压比焓扫描：常压 101.325 kPa 下水/蒸汽与 CO2
T_vec = linspace(300, 520, 40);
h_water = arrayfun(@(T) Lura.props('h', 'water', T, 101325.0) / 1e3, T_vec);
h_co2   = arrayfun(@(T) Lura.props('h', 'co2',   T, 101325.0) / 1e3, T_vec);
assert(all(isfinite(h_water)) && all(isfinite(h_co2)), '比焓扫描结果包含非有限值');

% 3. 两相饱和区 (T, x) 查表：373.15 K 饱和水/湿蒸汽/干蒸汽
h_liq = Lura.props_tx('h', 'water', 373.15, 0.0) / 1e3;
h_mix = Lura.props_tx('h', 'water', 373.15, 0.5) / 1e3;
h_vap = Lura.props_tx('h', 'water', 373.15, 1.0) / 1e3;
assert(h_liq < h_mix && h_mix < h_vap, '两相区比焓应随干度单调递增');
fprintf('373.15 K 饱和水比焓：x=0 -> %.2f kJ/kg | x=0.5 -> %.2f kJ/kg | x=1 -> %.2f kJ/kg\n', ...
    h_liq, h_mix, h_vap);

% 4. 绘制比焓-温度曲线（Octave 无头 CLI 模式下跳过绘图以避免 FLTK legend 段错误）
isOctaveHeadless = (exist('OCTAVE_VERSION', 'builtin') > 0) && (~exist('isguirunning', 'builtin') && ~exist('isguirunning', 'file') || ~isguirunning());
if isOctaveHeadless
    fprintf('[提示] 检测到 GNU Octave 无界面 CLI 模式，已跳过图形窗口绘制（物性数值校验已全部通过）。\n');
else
    try
        figure('Color', 'w');
        plot(T_vec, h_water, 'LineWidth', 2, 'DisplayName', '水/蒸汽 (101.325 kPa)'); hold on;
        plot(T_vec, h_co2,   'LineWidth', 2, 'DisplayName', 'CO2 (101.325 kPa)');
        xlabel('温度 T (K)'); ylabel('比焓 h (kJ/kg)');
        title('Ai4Energy Lura.m 调用 ESML 内置热物性曲线'); grid on; legend('show');
    catch plotErr
        fprintf('[提示] 当前运行环境无图形显示，跳过绘图：%s\n', plotErr.message);
    end
end
