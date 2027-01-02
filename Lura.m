classdef Lura < handle
    % Lura - Ai4Energy ESML v3.0.1 能源系统建模语言的跨运行时 M 语言接口（MATLAB / MWORKS.Syslab / GNU Octave 11+）
    %
    % 维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）
    % 官方规范：https://www.ai4energy.cn/esml/v3/
    %
    % 底层统一对接纯 Rust 求解内核：
    %   - 本地模式 (remote=false)：通过薄 FFI 适配层 Lura.abi_json 自动择优对接社区运行库
    %     （默认 libesml-3.0.1-20270102-linux-x86_64.so / esml-3.0.1-20270102-windows-x86_64.dll）：
    %     matlab (loadlibrary/calllib) -> syslab (jeval/jcall + bridges/EsmlBridge.jl) -> python (system + bridges/esml_bridge.py)，
    %     亦可通过环境变量 ESML_BACKEND=matlab|syslab|python 显式指定。
    %   - 远端模式 (remote=true) ：通过原生 webwrite/webread 对接 ESML_SERVER_URL (/v1/jobs 协议)
    %
    % 快速示例：
    %   m = Lura('HeaterBalance');
    %   m.Param('T_in', 300.0);
    %   m.Param('dT', 25.0);
    %   m.Var('T_out', 300.0);
    %   m.Equation('T_out = T_in + dT');
    %   chk = m.check();
    %   sol = m.solve();
    %   disp(sol.observables);

    properties (Constant)
        Version = '0.1.0'
        EsmlSpecVersion = '3.0.1'
        RuntimeVersion = '3.0.1'
        RuntimeDate = '20270102'
        EsmlXmlNamespace = 'https://www.ai4energy.cn/esml/v3'
    end

    properties
        Name = 'LuraModel'
        Remote = false
        Host = ''
        ApiKey = ''
        Timeout = 60
        TimeSpan = []
        TimeUnit = 's'
        Params = struct('name', {}, 'val', {}, 'unit', {})
        Vars = struct('name', {}, 'init', {}, 'lb', {}, 'ub', {}, 'unit', {}, 'decision', {})
        Eqs = {}
        ObjSense = ''
        ObjExpr = ''
        Tasks = struct('name', {}, 'kind', {}, 'tspan', {}, 'time_unit', {}, 'obs', {}, 'select', {}, 'solver', {})
    end

    methods
        function self = Lura(name, varargin)
            % 构造 Lura 模型对象；支持参数 'remote' / 'host'（兼容别名 'server'）/ 'api_key' / 'timeout'
            if nargin >= 1 && ~isempty(name)
                self.Name = char(name);
            end
            p = inputParser;
            addParameter(p, 'remote', false, @islogical);
            addParameter(p, 'host', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'server', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'api_key', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'timeout', 60, @isnumeric);
            parse(p, varargin{:});

            tOut = double(p.Results.timeout);
            if ~isscalar(tOut) || ~isreal(tOut) || ~isfinite(tOut) || tOut <= 0
                error('Lura:InvalidValue', '超时参数 timeout 必须为大于 0 的有限实数（单位：秒）。');
            end

            explicitHost = strtrim(char(p.Results.host));
            if isempty(explicitHost)
                explicitHost = strtrim(char(p.Results.server));
            end

            self.Remote = p.Results.remote;
            self.Host = explicitHost;
            self.ApiKey = char(p.Results.api_key);
            self.Timeout = tOut;

            if self.Remote
                self.Host = Lura.resolve_host(self.Host);
            end
        end

        function Param(self, name, val, varargin)
            % 声明模型参数；支持 Param(name, val)、Param(name, val, 'MPa') 及 Param(name, val, 'unit', 'MPa')
            nm = Lura.validate_symbol_name(name, '参数');
            self.assert_unique_symbol(nm);

            v = double(val);
            if ~isscalar(v) || ~isreal(v) || ~isfinite(v)
                error('Lura:InvalidValue', '参数 %s 的数值必须为有限实数标量，收到无效值。', nm);
            end

            unit = '';
            if numel(varargin) == 1
                unit = char(varargin{1});
            elseif numel(varargin) >= 2
                p = inputParser;
                addParameter(p, 'unit', '', @(x) ischar(x) || isstring(x));
                parse(p, varargin{:});
                unit = char(p.Results.unit);
            end
            idx = numel(self.Params) + 1;
            self.Params(idx).name = nm;
            self.Params(idx).val = v;
            self.Params(idx).unit = Lura.normalize_unit(unit);
        end

        function Var(self, name, init, varargin)
            % 声明模型变量；支持 Var(name, init, 'MPa') 简写及键值参数 'lb' / 'ub' / 'unit' / 'decision'
            nm = Lura.validate_symbol_name(name, '变量');
            self.assert_unique_symbol(nm);

            if nargin < 3, init = 0.0; end
            initVal = double(init);
            if ~isscalar(initVal) || ~isreal(initVal) || ~isfinite(initVal)
                error('Lura:InvalidValue', '变量 %s 的初值 init 必须为有限实数标量。', nm);
            end

            lbVal = NaN;
            ubVal = NaN;
            unitStr = '';
            decVal = NaN;
            if numel(varargin) == 1 && (ischar(varargin{1}) || isstring(varargin{1}))
                unitStr = char(varargin{1});
            elseif ~isempty(varargin)
                p = inputParser;
                addParameter(p, 'lb', NaN, @isnumeric);
                addParameter(p, 'ub', NaN, @isnumeric);
                addParameter(p, 'unit', '', @(x) ischar(x) || isstring(x));
                addParameter(p, 'decision', NaN, @(x) islogical(x) || isnumeric(x));
                parse(p, varargin{:});
                lbVal = double(p.Results.lb);
                ubVal = double(p.Results.ub);
                unitStr = char(p.Results.unit);
                decVal = double(p.Results.decision);
            end

            if ~isscalar(lbVal) || ~isreal(lbVal)
                error('Lura:InvalidBounds', '变量 %s 的下界 lb 必须为实数标量。', nm);
            end
            if ~isscalar(ubVal) || ~isreal(ubVal)
                error('Lura:InvalidBounds', '变量 %s 的上界 ub 必须为实数标量。', nm);
            end
            if isinf(lbVal) && lbVal < 0
                lbVal = NaN;
            elseif ~isnan(lbVal) && ~isfinite(lbVal)
                error('Lura:InvalidBounds', '变量 %s 的下界 lb 不可为 +Inf。', nm);
            end
            if isinf(ubVal) && ubVal > 0
                ubVal = NaN;
            elseif ~isnan(ubVal) && ~isfinite(ubVal)
                error('Lura:InvalidBounds', '变量 %s 的上界 ub 不可为 -Inf。', nm);
            end
            if ~isnan(lbVal) && ~isnan(ubVal) && lbVal > ubVal
                error('Lura:InvalidBounds', '变量 %s 的下界 lb=%g 大于上界 ub=%g，无法构成有效可行域。', nm, lbVal, ubVal);
            end

            idx = numel(self.Vars) + 1;
            self.Vars(idx).name = nm;
            self.Vars(idx).init = initVal;
            self.Vars(idx).lb = lbVal;
            self.Vars(idx).ub = ubVal;
            self.Vars(idx).unit = Lura.normalize_unit(unitStr);
            self.Vars(idx).decision = decVal;
        end

        function Equation(self, expr)
            % 追加单条等式或不等式方程
            eqStr = strtrim(char(expr));
            if isempty(eqStr)
                error('Lura:InvalidEquations', '方程表达式不可为空字符串。');
            end
            self.Eqs{end+1} = eqStr;
        end

        function Equations(self, exprList)
            % 批量追加多条方程（接受 cell 字符数组或 string 数组）
            if isstring(exprList)
                exprList = cellstr(exprList);
            end
            if ~iscell(exprList)
                error('Lura:InvalidEquations', 'Equations 需传入方程字符元胞数组或字符串数组。');
            end
            for i = 1:numel(exprList)
                self.Equation(exprList{i});
            end
        end

        function Minimize(self, expr)
            % 设置最小化目标函数
            objStr = strtrim(char(expr));
            if isempty(objStr)
                error('Lura:InvalidObjective', '目标函数表达式不可为空字符串。');
            end
            self.ObjSense = 'min';
            self.ObjExpr = objStr;
        end

        function Maximize(self, expr)
            % 设置最大化目标函数
            objStr = strtrim(char(expr));
            if isempty(objStr)
                error('Lura:InvalidObjective', '目标函数表达式不可为空字符串。');
            end
            self.ObjSense = 'max';
            self.ObjExpr = objStr;
        end

        function set_tspan(self, t0, t1, timeUnit)
            % 设置动态仿真的时间区间与时间单位（支持 s / ms / us / min / h / d）
            if nargin < 4 || isempty(timeUnit), timeUnit = 's'; end
            a = double(t0);
            b = double(t1);
            if ~isscalar(a) || ~isscalar(b) || ~isreal(a) || ~isreal(b) || ~isfinite(a) || ~isfinite(b) || b <= a
                error('Lura:InvalidTimeSpan', '时间区间必须满足有限实数 t1 > t0，收到 [%g, %g]。', a, b);
            end
            tu = Lura.validate_time_unit(timeUnit);
            self.TimeSpan = [a, b];
            self.TimeUnit = tu;
        end

        function Task(self, name, kind, varargin)
            % 显式挂载附加求解任务（steady / simulate / optimize）；
            % 兼容 Task(name, kind, [t0, t1])，亦支持名值对 'tspan' / 'time_unit' / 'obs' / 'select' / 'solver'
            tName = Lura.sanitize_ident(name, 'lura_task');
            if nargin < 3 || isempty(kind), kind = 'steady'; end
            tKind = lower(strtrim(char(kind)));
            if ~any(strcmp(tKind, {'steady', 'simulate', 'optimize'}))
                error('Lura:InvalidTask', '不支持的任务类型 "%s"，仅支持 steady / simulate / optimize。', tKind);
            end

            posTspan = [];
            nvArgs = varargin;
            if ~isempty(nvArgs) && isnumeric(nvArgs{1})
                posTspan = double(nvArgs{1});
                nvArgs = nvArgs(2:end);
            end

            p = inputParser;
            addParameter(p, 'tspan', posTspan, @isnumeric);
            addParameter(p, 'time_unit', self.TimeUnit, @(x) ischar(x) || isstring(x));
            addParameter(p, 'obs', {}, @(x) iscell(x) || isstring(x) || ischar(x));
            addParameter(p, 'select', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'solver', '', @(x) ischar(x) || isstring(x));
            parse(p, nvArgs{:});

            ts = double(p.Results.tspan);
            if ~isempty(ts)
                if numel(ts) ~= 2 || ~all(isfinite(ts)) || ts(2) <= ts(1)
                    error('Lura:InvalidTimeSpan', '任务 %s 的 tspan 必须为满足 t1 > t0 的二元有限实数向量。', tName);
                end
            end
            tu = Lura.validate_time_unit(p.Results.time_unit);

            obsRaw = p.Results.obs;
            obsList = {};
            if ischar(obsRaw)
                if ~isempty(strtrim(obsRaw)), obsList = {strtrim(obsRaw)}; end
            elseif isstring(obsRaw)
                obsList = cellstr(obsRaw);
            elseif iscell(obsRaw)
                obsList = cellfun(@(x) strtrim(char(x)), obsRaw, 'UniformOutput', false);
            end

            idx = numel(self.Tasks) + 1;
            self.Tasks(idx).name = tName;
            self.Tasks(idx).kind = tKind;
            self.Tasks(idx).tspan = ts;
            self.Tasks(idx).time_unit = tu;
            self.Tasks(idx).obs = obsList;
            self.Tasks(idx).select = strtrim(char(p.Results.select));
            self.Tasks(idx).solver = strtrim(char(p.Results.solver));
        end

        function info = summary(self)
            % 返回当前模型的结构摘要（模式、参数/变量/决策变量/方程数、自由度与社区版规模合规判定）
            mode = self.infer_mode();
            nVars = numel(self.Vars);
            nParams = numel(self.Params);
            nEqsTotal = numel(self.Eqs);
            nEqPure = 0;
            for i = 1:nEqsTotal
                s = strtrim(self.Eqs{i});
                if Lura.str_contains(s, '=') && ~Lura.str_contains(s, '<=') && ~Lura.str_contains(s, '>=') && ...
                        ~Lura.str_contains(s, '!=') && ~Lura.str_contains(s, '<') && ~Lura.str_contains(s, '>')
                    nEqPure = nEqPure + 1;
                end
            end
            nDecs = 0;
            if strcmp(mode, 'optimize')
                [stateMask, ~] = self.match_opt_state_vars();
                nDecs = sum(~stateMask);
            end
            info = struct( ...
                'name', self.Name, ...
                'version', Lura.Version, ...
                'esml_spec_version', Lura.EsmlSpecVersion, ...
                'mode', mode, ...
                'n_params', nParams, ...
                'n_vars', nVars, ...
                'n_decisions', nDecs, ...
                'n_eqs', nEqsTotal, ...
                'n_equalities', nEqPure, ...
                'dof', nVars - nEqPure, ...
                'n_tasks', numel(self.Tasks), ...
                'remote', self.Remote, ...
                'within_community_limit', (nVars <= 256) && (nEqPure <= 256) && (nDecs <= 32));
        end

        function src = to_esml(self)
            % 编译输出标准 ESML v3.0.1 紧凑文本（ESML-T）源码（优化模式自动执行缩减空间二部图匹配）
            mode = self.infer_mode();
            anyOpt = strcmp(mode, 'optimize');
            if ~anyOpt
                for k = 1:numel(self.Tasks)
                    if strcmp(self.Tasks(k).kind, 'optimize')
                        anyOpt = true;
                        break;
                    end
                end
            end
            if anyOpt
                [stateMask, matchedEqMask] = self.match_opt_state_vars();
            else
                stateMask = false(1, numel(self.Vars));
                matchedEqMask = false(1, numel(self.Eqs));
            end

            ident = Lura.sanitize_ident(self.Name, 'LuraModel');
            modelName = [ident 'Model'];
            lines = {sprintf('esml %s version "%s"', ident, Lura.EsmlSpecVersion), '', sprintf('model %s {', modelName)};

            for i = 1:numel(self.Params)
                pr = self.Params(i);
                ty = Lura.infer_type(pr.unit);
                u = Lura.fmt_unit(pr.unit);
                lines{end+1} = sprintf('  param %s : %s%s = %.15g', pr.name, ty, u, pr.val); %#ok<AGROW>
            end

            % 带物理量纲变量的上下界生成同量纲参数，严格满足 ESML Dim8 量纲检查；
            % 对优化模式下的仿射单位状态变量（degC / 表压），额外声明零差值基准参数
            for i = 1:numel(self.Vars)
                vr = self.Vars(i);
                ty = Lura.infer_type(vr.unit);
                u = Lura.fmt_unit(vr.unit);
                isOptState = anyOpt && stateMask(i);
                isAffineUnit = any(strcmp(vr.unit, {'degC', 'Pag', 'kPag', 'MPag', 'barg'}));
                if ~isempty(vr.unit) && ~strcmp(ty, 'Real')
                    if ~isnan(vr.lb)
                        pLb = Lura.bound_ident('_lb_val', vr.name);
                        lines{end+1} = sprintf('  param %s : %s%s = %.15g', pLb, ty, u, vr.lb); %#ok<AGROW>
                        if isOptState && isAffineUnit
                            pLbZ = Lura.bound_ident('_lb_zero', vr.name);
                            if strcmp(vr.unit, 'degC')
                                lines{end+1} = sprintf('  param %s : TemperatureDifference [deltaK] = 0.0', pLbZ); %#ok<AGROW>
                            else
                                lines{end+1} = sprintf('  param %s : Pressure [Pa] = 0.0', pLbZ); %#ok<AGROW>
                            end
                        end
                    end
                    if ~isnan(vr.ub)
                        pUb = Lura.bound_ident('_ub_val', vr.name);
                        lines{end+1} = sprintf('  param %s : %s%s = %.15g', pUb, ty, u, vr.ub); %#ok<AGROW>
                        if isOptState && isAffineUnit
                            pUbZ = Lura.bound_ident('_ub_zero', vr.name);
                            if strcmp(vr.unit, 'degC')
                                lines{end+1} = sprintf('  param %s : TemperatureDifference [deltaK] = 0.0', pUbZ); %#ok<AGROW>
                            else
                                lines{end+1} = sprintf('  param %s : Pressure [Pa] = 0.0', pUbZ); %#ok<AGROW>
                            end
                        end
                    end
                end
            end

            for i = 1:numel(self.Vars)
                vr = self.Vars(i);
                ty = Lura.infer_type(vr.unit);
                u = Lura.fmt_unit(vr.unit);
                prefix = 'var';
                if anyOpt && ~stateMask(i)
                    prefix = 'decision var';
                end
                lines{end+1} = sprintf('  %s %s : %s%s init %.15g', prefix, vr.name, ty, u, vr.init); %#ok<AGROW>
            end

            for i = 1:numel(self.Vars)
                vr = self.Vars(i);
                ty = Lura.infer_type(vr.unit);
                hasTypedUnit = ~isempty(vr.unit) && ~strcmp(ty, 'Real');
                isOptState = anyOpt && stateMask(i);
                isAffineUnit = any(strcmp(vr.unit, {'degC', 'Pag', 'kPag', 'MPag', 'barg'}));
                if ~isnan(vr.lb)
                    conLb = Lura.bound_ident('_lb', vr.name);
                    if hasTypedUnit
                        pLb = Lura.bound_ident('_lb_val', vr.name);
                        if isOptState && isAffineUnit
                            pLbZ = Lura.bound_ident('_lb_zero', vr.name);
                            lines{end+1} = sprintf('  con %s : (%s - %s) >= %s', conLb, vr.name, pLb, pLbZ); %#ok<AGROW>
                        elseif isOptState
                            lines{end+1} = sprintf('  con %s : (1.0 * %s) >= %s', conLb, vr.name, pLb); %#ok<AGROW>
                        else
                            lines{end+1} = sprintf('  con %s : %s >= %s', conLb, vr.name, pLb); %#ok<AGROW>
                        end
                    else
                        if isOptState
                            lines{end+1} = sprintf('  con %s : (%s - (%.15g)) >= 0.0', conLb, vr.name, vr.lb); %#ok<AGROW>
                        else
                            lines{end+1} = sprintf('  con %s : %s >= %.15g', conLb, vr.name, vr.lb); %#ok<AGROW>
                        end
                    end
                end
                if ~isnan(vr.ub)
                    conUb = Lura.bound_ident('_ub', vr.name);
                    if hasTypedUnit
                        pUb = Lura.bound_ident('_ub_val', vr.name);
                        if isOptState && isAffineUnit
                            pUbZ = Lura.bound_ident('_ub_zero', vr.name);
                            lines{end+1} = sprintf('  con %s : (%s - %s) <= %s', conUb, vr.name, pUb, pUbZ); %#ok<AGROW>
                        elseif isOptState
                            lines{end+1} = sprintf('  con %s : (1.0 * %s) <= %s', conUb, vr.name, pUb); %#ok<AGROW>
                        else
                            lines{end+1} = sprintf('  con %s : %s <= %s', conUb, vr.name, pUb); %#ok<AGROW>
                        end
                    else
                        if isOptState
                            lines{end+1} = sprintf('  con %s : (%s - (%.15g)) <= 0.0', conUb, vr.name, vr.ub); %#ok<AGROW>
                        else
                            lines{end+1} = sprintf('  con %s : %s <= %.15g', conUb, vr.name, vr.ub); %#ok<AGROW>
                        end
                    end
                end
            end

            for i = 1:numel(self.Eqs)
                eqStr = strtrim(self.Eqs{i});
                kw = 'eq';
                if Lura.str_contains(eqStr, '<=') || Lura.str_contains(eqStr, '>=') || Lura.str_contains(eqStr, '!=') || ...
                        Lura.str_contains(eqStr, '<') || Lura.str_contains(eqStr, '>')
                    kw = 'con';
                elseif anyOpt && ~matchedEqMask(i)
                    kw = 'con';
                end
                lines{end+1} = sprintf('  %s e%d : %s', kw, i, eqStr); %#ok<AGROW>
            end

            if ~isempty(self.ObjSense)
                lines{end+1} = '  var obj_expr_1 : Real init 0.0'; %#ok<AGROW>
                lines{end+1} = sprintf('  eq eq_obj_expr_1 : obj_expr_1 = %s', self.ObjExpr); %#ok<AGROW>
                lines{end+1} = sprintf('  obj %s obj1 : obj_expr_1', self.ObjSense); %#ok<AGROW>
            end

            lines{end+1} = '}';
            lines{end+1} = '';
            lines{end+1} = 'system S {';
            lines{end+1} = sprintf('  inst m : %s', modelName);
            lines{end+1} = '}';
            lines{end+1} = '';
            lines{end+1} = sprintf('task lura_%s : %s (system=S) {', mode, mode);
            if strcmp(mode, 'simulate') && numel(self.TimeSpan) == 2
                tu = Lura.validate_time_unit(self.TimeUnit);
                lines{end+1} = sprintf('  tspan %.15g %s .. %.15g %s', self.TimeSpan(1), tu, self.TimeSpan(2), tu);
            end
            if ~isempty(self.ObjSense)
                lines{end+1} = '  select m.obj1';
            end
            for i = 1:numel(self.Vars)
                vr = self.Vars(i);
                lines{end+1} = sprintf('  obs m.%s%s', vr.name, Lura.fmt_unit(vr.unit)); %#ok<AGROW>
            end
            lines{end+1} = '}';

            for k = 1:numel(self.Tasks)
                tk = self.Tasks(k);
                lines{end+1} = ''; %#ok<AGROW>
                lines{end+1} = sprintf('task %s : %s (system=S) {', tk.name, tk.kind); %#ok<AGROW>
                if numel(tk.tspan) == 2
                    tkUnit = self.TimeUnit;
                    if isfield(tk, 'time_unit') && ~isempty(tk.time_unit)
                        tkUnit = tk.time_unit;
                    end
                    tkUnit = Lura.validate_time_unit(tkUnit);
                    lines{end+1} = sprintf('  tspan %.15g %s .. %.15g %s', tk.tspan(1), tkUnit, tk.tspan(2), tkUnit); %#ok<AGROW>
                end
                if isfield(tk, 'solver') && ~isempty(tk.solver)
                    lines{end+1} = sprintf('  solver %s', Lura.sanitize_ident(tk.solver, 'auto')); %#ok<AGROW>
                end
                if isfield(tk, 'select') && ~isempty(tk.select)
                    lines{end+1} = sprintf('  select %s', tk.select); %#ok<AGROW>
                elseif strcmp(tk.kind, 'optimize') && ~isempty(self.ObjSense)
                    lines{end+1} = '  select m.obj1'; %#ok<AGROW>
                end
                hasObsFilter = isfield(tk, 'obs') && ~isempty(tk.obs);
                for i = 1:numel(self.Vars)
                    vr = self.Vars(i);
                    if hasObsFilter
                        if ~any(strcmp(tk.obs, vr.name)) && ~any(strcmp(tk.obs, ['m.' vr.name]))
                            continue;
                        end
                    end
                    lines{end+1} = sprintf('  obs m.%s%s', vr.name, Lura.fmt_unit(vr.unit)); %#ok<AGROW>
                end
                lines{end+1} = '}'; %#ok<AGROW>
            end

            src = strjoin(lines, newline);
        end

        function report = check(self)
            % 求解前执行 ESML v3.0.1 语法、量纲与规模预检（调用 esml_public_check）
            report = Lura.check_esml(self.to_esml());
        end

        function xml = to_xml(self)
            % 导出带官方命名空间 xmlns="https://www.ai4energy.cn/esml/v3" 的规范 XML
            xml = Lura.fmt_esml(self.to_esml(), true);
        end

        function to_esmlx(self, varargin) %#ok<INUSD>
            % 导出加密模型包 .esmlx（商业版与旗舰内核专属功能，当前接口占位）
            error('Lura:CommercialFeature', ...
                ['[LURA-LIB-003] .esmlx 加密模型封装与纯内存解密直算仅面向 Ai4Energy 商业版及旗舰求解内核提供' ...
                 '（用于保护核心机理方程与行业模型库知识产权）。' ...
                 '详情请参阅 RUNTIME_LICENSE.md 或联系 mingtao@xjtu.edu.cn。']);
        end

        function sol = solve(self, taskName)
            % 求解当前模型（可选指定 taskName；按 Remote 自动路由本地运行库或远端 /v1/jobs，并统一规范化 values/time/series）
            if nargin < 2, taskName = ''; end
            src = self.to_esml();
            if self.Remote
                sol = Lura.run_remote(src, self.Host, taskName, self.ApiKey, self.Timeout);
                sol = Lura.normalize_solution(sol, 'remote', '', self.Vars);
            else
                sol = Lura.run_local(src, taskName);
                sol = Lura.normalize_solution(sol, 'local', '', self.Vars);
            end
        end
    end

    methods (Access = private)
        function assert_unique_symbol(self, nm)
            % 校验参数/变量标识符在当前模型中无重复声明
            for i = 1:numel(self.Params)
                if strcmp(self.Params(i).name, nm)
                    error('Lura:DuplicateSymbol', '符号 "%s" 已作为模型参数声明，不可重复定义。', nm);
                end
            end
            for i = 1:numel(self.Vars)
                if strcmp(self.Vars(i).name, nm)
                    error('Lura:DuplicateSymbol', '符号 "%s" 已作为模型变量声明，不可重复定义。', nm);
                end
            end
        end

        function mode = infer_mode(self)
            if ~isempty(self.ObjSense)
                mode = 'optimize';
                return;
            end
            if numel(self.TimeSpan) == 2
                mode = 'simulate';
                return;
            end
            for i = 1:numel(self.Eqs)
                if Lura.str_contains(self.Eqs{i}, 'der(')
                    mode = 'simulate';
                    return;
                end
            end
            mode = 'steady';
        end

        function tf = is_decision_var(self, mode, vr)
            if ~strcmp(mode, 'optimize')
                tf = false;
                return;
            end
            [stateMask, ~] = self.match_opt_state_vars();
            for i = 1:numel(self.Vars)
                if strcmp(self.Vars(i).name, vr.name)
                    tf = ~stateMask(i);
                    return;
                end
            end
            tf = true;
        end

        function [stateMask, matchedEqMask] = match_opt_state_vars(self)
            % 为 optimize 模式执行缩减空间二部图最大匹配（Reduced-Space NLP）：
            % 将等式约束 1-to-1 匹配至状态变量 var（内层精确求解），其余变量为 decision var。
            nVars = numel(self.Vars);
            nEqs = numel(self.Eqs);
            stateMask = false(1, nVars);
            matchedEqMask = false(1, nEqs);
            if nVars <= 1 || nEqs == 0
                return;
            end

            varNames = cell(1, nVars);
            for i = 1:nVars
                varNames{i} = self.Vars(i).name;
            end

            hasExplicit = false;
            explicitStateAllowed = false(1, nVars);
            for i = 1:nVars
                if ~isnan(self.Vars(i).decision)
                    hasExplicit = true;
                end
            end
            if hasExplicit
                for i = 1:nVars
                    explicitStateAllowed(i) = isnan(self.Vars(i).decision) || (self.Vars(i).decision == 0);
                end
                stateMask = explicitStateAllowed;
            end

            eqIndices = [];
            adj = cell(1, nEqs);
            for ei = 1:nEqs
                eqStr = strtrim(self.Eqs{ei});
                if ~Lura.str_contains(eqStr, '=') || Lura.str_contains(eqStr, '<=') || Lura.str_contains(eqStr, '>=') || ...
                        Lura.str_contains(eqStr, '!=') || Lura.str_contains(eqStr, '==') || Lura.str_contains(eqStr, '<') || Lura.str_contains(eqStr, '>')
                    continue;
                end
                toks = regexp(eqStr, '\<[A-Za-z_][A-Za-z0-9_]*\>', 'match');
                cands = [];
                for ti = 1:numel(toks)
                    vi = find(strcmp(varNames, toks{ti}), 1);
                    if ~isempty(vi) && ~any(cands == vi)
                        if ~hasExplicit || explicitStateAllowed(vi)
                            cands(end+1) = vi; %#ok<AGROW>
                        end
                    end
                end
                if isempty(cands)
                    continue;
                end

                explicitLhs = '';
                explicitRhs = '';
                eqParts = strsplit(eqStr, '=');
                if numel(eqParts) == 2
                    lhsTrim = strtrim(eqParts{1});
                    rhsTrim = strtrim(eqParts{2});
                    li = find(strcmp(varNames, lhsTrim), 1);
                    if ~isempty(li) && isnan(self.Vars(li).lb) && isnan(self.Vars(li).ub)
                        explicitLhs = lhsTrim;
                    end
                    ri = find(strcmp(varNames, rhsTrim), 1);
                    if ~isempty(ri) && isnan(self.Vars(ri).lb) && isnan(self.Vars(ri).ub)
                        explicitRhs = rhsTrim;
                    end
                end

                prio = zeros(numel(cands), 3);
                for ci = 1:numel(cands)
                    vi = cands(ci);
                    vr = self.Vars(vi);
                    if strcmp(vr.name, explicitLhs) || strcmp(vr.name, explicitRhs)
                        prio(ci, :) = [0, 0, vi];
                    elseif isnan(vr.lb) && isnan(vr.ub)
                        prio(ci, :) = [1, 0, vi];
                    else
                        if ~isnan(vr.lb) && ~isnan(vr.ub)
                            spanKey = -(vr.ub - vr.lb);
                        else
                            spanKey = -Inf;
                        end
                        prio(ci, :) = [2, spanKey, -vi];
                    end
                end
                [~, ord] = sortrows(prio, [1, 2, 3]);
                adj{ei} = cands(ord);
                eqIndices(end+1) = ei; %#ok<AGROW>
            end

            if isempty(eqIndices)
                return;
            end

            degMat = zeros(numel(eqIndices), 2);
            for k = 1:numel(eqIndices)
                degMat(k, :) = [numel(adj{eqIndices(k)}), eqIndices(k)];
            end
            [~, eqOrd] = sortrows(degMat, [1, 2]);
            eqIndices = eqIndices(eqOrd);

            matchVarToEq = zeros(1, nVars);
            if hasExplicit
                maxState = sum(explicitStateAllowed);
            else
                maxState = nVars - 1;
            end
            matchedCount = 0;
            for k = 1:numel(eqIndices)
                if matchedCount >= maxState
                    break;
                end
                ei = eqIndices(k);
                [okAug, matchVarToEq, ~] = Lura.kuhn_augment(ei, adj, matchVarToEq, false(1, nVars));
                if okAug
                    matchedCount = matchedCount + 1;
                end
            end

            for vi = 1:nVars
                if matchVarToEq(vi) > 0
                    if ~hasExplicit
                        stateMask(vi) = true;
                    end
                    matchedEqMask(matchVarToEq(vi)) = true;
                end
            end
        end
    end

    methods (Static)
        function url = resolve_host(explicitHost)
            % 解析远端 ESML 求解服务地址（严格优先级：显式 host/server -> 环境变量 ESML_SERVER_URL；不读已废弃旧变量）
            if nargin < 1, explicitHost = ''; end
            url = strtrim(char(explicitHost));
            if isempty(url)
                url = strtrim(getenv('ESML_SERVER_URL'));
            end
            if isempty(url)
                error('Lura:NoRemoteHost', ...
                    '[LURA-LIB-005] 启用 remote=true 时必须传入 ''host''/''server'' 或设置环境变量 ESML_SERVER_URL（ESML_SERVER_URL 仅用于远端求解，不用于下载运行库或标准库）。');
            end
            if ~startsWith(url, 'http://') && ~startsWith(url, 'https://')
                error('Lura:InvalidHost', '[LURA-LIB-005] 远端 ESML 服务地址必须以 http:// 或 https:// 开头：%s', url);
            end
            while endsWith(url, '/')
                url = url(1:end-1);
            end
        end

        function backend = resolve_backend()
            % 解析本地 C-ABI 适配后端：支持环境变量 ESML_BACKEND=matlab|syslab|python（留空或 auto 自动探测）
            % 自动探测优先级：matlab (loadlibrary/calllib) -> syslab (jeval/jcall + bridges/EsmlBridge.jl) -> python (system + bridges/esml_bridge.py)
            envVal = lower(strtrim(getenv('ESML_BACKEND')));
            if ~isempty(envVal) && ~strcmp(envVal, 'auto')
                if any(strcmp(envVal, {'matlab', 'syslab', 'python'}))
                    backend = envVal;
                    return;
                end
                error('Lura:InvalidBackend', ...
                    '不支持的环境变量 ESML_BACKEND="%s"，允许值为 matlab / syslab / python（或留空自动探测）。', envVal);
            end
            if Lura.has_matlab_ffi()
                backend = 'matlab';
                return;
            end
            if Lura.has_syslab_bridge()
                backend = 'syslab';
                return;
            end
            backend = 'python';
        end

        function raw = abi_json(op, varargin)
            % 薄 FFI 适配层：按 ESML_BACKEND（自动或显式）分派 C-ABI 调用，统一返回 JSON/UTF-8 字符向量
            % 支持 op：abi / version / fluids / check / fmt / run / props_tp / props_tx
            persistent autoFallbackPython
            if isempty(autoFallbackPython)
                autoFallbackPython = false;
            end
            envVal = lower(strtrim(getenv('ESML_BACKEND')));
            isAuto = isempty(envVal) || strcmp(envVal, 'auto');
            backend = Lura.resolve_backend();
            if strcmp(backend, 'matlab') && isAuto && autoFallbackPython
                backend = 'python';
            end
            switch backend
                case 'matlab'
                    try
                        raw = Lura.abi_call_matlab(op, varargin{:});
                    catch ME
                        if isAuto && (strcmp(ME.identifier, 'Lura:LoadLibraryFailed') || ~isempty(strfind(lower(ME.message), 'loadlibrary'))) %#ok<STREMP>
                            autoFallbackPython = true;
                            warning('Lura:AutoFallbackPython', ...
                                'MATLAB 原生 loadlibrary 不可用（通常因未安装 MinGW-w64 等 C 编译器），已自动回退至零依赖 Python 桥（bridges/esml_bridge.py）。如需原生 FFI，请安装 MATLAB Support for MinGW-w64 C/C++ Compiler。');
                            raw = Lura.abi_call_python(op, varargin{:});
                        else
                            rethrow(ME);
                        end
                    end
                case 'syslab'
                    raw = Lura.abi_call_syslab(op, varargin{:});
                case 'python'
                    raw = Lura.abi_call_python(op, varargin{:});
                otherwise
                    error('Lura:InvalidBackend', '不支持的本地 C-ABI 后端：%s', backend);
            end
        end

        function ensure_lib()
            % 确保当前激活本地后端（matlab / syslab / python）对应的 ESML 社区运行库已就绪
            backend = Lura.resolve_backend();
            libPath = Lura.resolve_lib_path();
            if ~isfile(libPath)
                error('Lura:LibNotFound', ...
                    '未找到本地 ESML 社区运行库：%s（请先执行 Lura.install_runtime() 一键下载，或设置环境变量 ESML_PUBLIC_LIB）', libPath);
            end
            switch backend
                case 'matlab'
                    if libisloaded('libesml_public')
                        return;
                    end
                    rootDir = fileparts(mfilename('fullpath'));
                    hdr = fullfile(rootDir, 'include', 'esml_public.h');
                    try
                        loadlibrary(libPath, hdr, 'alias', 'libesml_public');
                    catch ME
                        error('Lura:LoadLibraryFailed', ...
                            'MATLAB loadlibrary 加载 %s 失败（%s）。若本机未配置 C 编译器，可执行 setenv(''ESML_BACKEND'', ''python'') 切换至零依赖 Python 桥。', ...
                            libPath, ME.message);
                    end
                case 'syslab'
                    Lura.ensure_syslab_bridge(libPath);
                case 'python'
                    rootDir = fileparts(mfilename('fullpath'));
                    bridgePy = fullfile(rootDir, 'bridges', 'esml_bridge.py');
                    if ~isfile(bridgePy)
                        error('Lura:BridgeNotFound', '未找到 Python C-ABI 桥接脚本：%s', bridgePy);
                    end
                otherwise
                    error('Lura:InvalidBackend', '不支持的本地 C-ABI 后端：%s', backend);
            end
        end

        function unload_lib()
            % 卸载已加载的本地 ESML 社区运行库（便于切换 ESML_PUBLIC_LIB、切换后端或清理会话）
            if Lura.has_matlab_ffi() && libisloaded('libesml_public')
                unloadlibrary('libesml_public');
            end
            if Lura.has_syslab_bridge()
                try
                    jeval('if isdefined(Main, :EsmlBridge); EsmlBridge.unloadlib(); end');
                catch
                end
            end
        end

        function ver = abi_version()
            % 返回本地社区运行库 C-ABI 版本号（对应 esml_public_abi_version）
            raw = strtrim(Lura.abi_json('abi'));
            ver = uint32(str2double(raw));
        end

        function verStr = engine_version()
            % 返回本地社区运行库内核版本号（对应 esml_public_version）
            verStr = strtrim(Lura.abi_json('version'));
        end

        function fluids = allowed_fluids()
            % 返回本地社区运行库内置支持的参考工质清单（对应 esml_public_allowed_fluids）
            raw = Lura.abi_json('fluids');
            parsed = jsondecode(raw);
            if iscell(parsed)
                fluids = cellfun(@char, parsed, 'UniformOutput', false);
            elseif isstring(parsed)
                fluids = cellstr(parsed);
            elseif ischar(parsed)
                fluids = {parsed};
            else
                fluids = {'water', 'air', 'co2', 'r134a', 'nh3', 'ch4'};
            end
            fluids = reshape(fluids, 1, []);
        end

        function name = runtime_filename()
            % 当前平台带“版本-日期”标签的官方运行库文件名（如 libesml-3.0.1-20270102-linux-x86_64.so）
            % 说明：官方当前发布 Linux x86_64 与 Windows x86_64 预编译运行库，macOS (darwin) 仅作命名占位，macOS 请使用远端模式。
            ver = Lura.RuntimeVersion; dt = Lura.RuntimeDate;
            if ispc
                name = sprintf('esml-%s-%s-windows-x86_64.dll', ver, dt);
            elseif Lura.is_mac()
                name = sprintf('libesml-%s-%s-darwin-x86_64.dylib', ver, dt);
            else
                name = sprintf('libesml-%s-%s-linux-x86_64.so', ver, dt);
            end
        end

        function bases = esml_distribution_bases(subdir)
            % 官方分发地址（ESML_SERVER_URL 仅用于远端求解，不参与下载）
            bases = {['https://www.ai4energy.cn/esml/v3/' char(subdir)]};
        end

        function cacheDir = runtime_cache_dir()
            % 返回运行库默认缓存目录（无 Java 硬依赖：按序回退 ESML_CACHE_DIR -> USERPROFILE/HOME -> tempdir()）
            envCache = strtrim(getenv('ESML_CACHE_DIR'));
            if ~isempty(envCache)
                cacheDir = envCache;
                return;
            end
            homeDir = Lura.user_home_dir();
            if ~isempty(homeDir)
                cacheDir = fullfile(homeDir, '.cache', 'esml');
            else
                cacheDir = fullfile(tempdir(), 'esml-cache');
            end
        end

        function dest = install_runtime(force, varargin)
            % 按官方 ESML 分发地址 -> GitHub Release 的顺序下载并强制 SHA-256 校验社区运行库
            if nargin < 1 || isempty(force), force = false; end
            p = inputParser;
            addParameter(p, 'mirror_url', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'cache_dir', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'tag', ['v' Lura.RuntimeVersion '-runtime'], @(x) ischar(x) || isstring(x));
            parse(p, varargin{:});

            if ~(ispc || (isunix && ~Lura.is_mac()))
                error('Lura:UnsupportedPlatform', '当前平台暂无预编译社区运行库，请设置 ESML_PUBLIC_LIB 或使用 remote=true。');
            end
            asset = Lura.runtime_filename();
            cacheDir = strtrim(char(p.Results.cache_dir));
            if isempty(cacheDir)
                cacheDir = Lura.runtime_cache_dir();
            end
            if ~exist(cacheDir, 'dir'), mkdir(cacheDir); end
            dest = fullfile(cacheDir, asset);
            if isfile(dest) && ~logical(force)
                return;
            end

            mUrl = strtrim(char(p.Results.mirror_url));
            if ~isempty(mUrl)
                while endsWith(mUrl, '/'), mUrl = mUrl(1:end-1); end
                bases = {mUrl};
            else
                bases = Lura.esml_distribution_bases('runtime');
            end
            bases{end+1} = ['https://github.com/ai4energy/esml/releases/download/' char(p.Results.tag)];

            pinnedSha = Lura.default_platform_sha256();
            tmpDest = [dest '.tmp'];
            lastErr = '';
            sumNames = {'SHA256SUMS.txt', 'SHA256SUMS'};
            for k = 1:numel(bases)
                expectedSha = pinnedSha;
                for si = 1:numel(sumNames)
                    try
                        sumsTxt = Lura.read_url_text([bases{k} '/' sumNames{si}], 20);
                        lines = Lura.str_splitlines(char(sumsTxt));
                        foundSum = false;
                        for li = 1:numel(lines)
                            parts = strsplit(strtrim(lines{li}));
                            if numel(parts) >= 2 && strcmp(regexprep(parts{2}, '^\*', ''), asset)
                                expectedSha = lower(parts{1});
                                foundSum = true;
                                break;
                            end
                        end
                        if foundSum
                            break;
                        end
                    catch
                        % 尝试下一个校验清单文件名，全部不可达时回退官方内置钉死哈希
                    end
                end

                try
                    if isempty(expectedSha)
                        error('Lura:RuntimeChecksum', ...
                            '[LURA-LIB-004] 缺少运行库 %s 的期望 SHA-256 校验和，拒绝无校验落盘。', asset);
                    end
                    Lura.download_file(tmpDest, [bases{k} '/' asset], 120);
                    gotSha = lower(Lura.sha256_file(tmpDest));
                    if ~strcmp(gotSha, expectedSha)
                        error('Lura:RuntimeChecksum', ...
                            '[LURA-LIB-004] 运行库 %s SHA-256 校验失败：期望 %s，实际 %s。', ...
                            asset, expectedSha, gotSha);
                    end
                    movefile(tmpDest, dest, 'f');
                    return;
                catch ME
                    lastErr = ME.message;
                    if isfile(tmpDest), delete(tmpDest); end
                end
            end
            error('Lura:DownloadFailed', '下载社区运行库 %s 失败：%s', asset, lastErr);
        end

        function report = check_esml(sourceOrPath)
            % 对 ESML-T 或 ESML XML 文档执行语法、类型、量纲与规模预检（对应 esml_public_check）
            txt = char(sourceOrPath);
            if ~Lura.str_contains(txt, newline) && isfile(txt)
                txt = Lura.read_utf8_file(txt);
            end
            report = jsondecode(Lura.abi_json('check', txt));
        end

        function text = fmt_esml(src, toXml)
            % 规范化 ESML-T 或与标准 ESML v3.0.1 XML 双向互转（对应 esml_public_fmt）
            if nargin < 2, toXml = false; end
            env = jsondecode(Lura.abi_json('fmt', src, logical(toXml)));
            if ~isfield(env, 'ok') || ~env.ok
                error('Lura:FmtError', 'ESML 格式化失败：%s', Lura.to_json(env));
            end
            text = env.text;
        end

        function sol = run_local(src, taskName)
            % 调用本地社区运行库执行 ESML 源码（对应 esml_public_run），返回含 values/time/series/backend 的规范化结构
            if nargin < 2, taskName = ''; end
            rawJson = Lura.abi_json('run', src, taskName);
            sol = jsondecode(rawJson);
            if ~isfield(sol, 'ok') || ~sol.ok
                error('Lura:SolveError', 'ESML 本地求解失败：%s', Lura.to_json(sol));
            end
            sol = Lura.normalize_solution(sol, 'local', rawJson, struct([]));
        end

        function val = props(propName, fluidName, varargin)
            % 热物性查表（内置 6 种参考工质，带三相点/临界点物理域护栏）：
            %   - 位置参单相：Lura.props('h', 'water', T, p)
            %   - 名值对单相：Lura.props('h', 'water', 'T', T, 'p', p)
            %   - 名值对两相：Lura.props('h', 'water', 'T', T, 'x', x)
            if numel(varargin) == 2 && isnumeric(varargin{1}) && isnumeric(varargin{2})
                Tval = double(varargin{1});
                pval = double(varargin{2});
                xval = NaN;
            else
                p = inputParser;
                addParameter(p, 'T', NaN, @isnumeric);
                addParameter(p, 'p', NaN, @isnumeric);
                addParameter(p, 'x', NaN, @isnumeric);
                parse(p, varargin{:});
                Tval = double(p.Results.T);
                pval = double(p.Results.p);
                xval = double(p.Results.x);
                if ~isnan(xval) && ~isnan(pval)
                    error('Lura:PropsDomainError', 'Lura.props 不可同时传入压力 ''p'' 与干度 ''x''，请二选一。');
                end
                if ~isnan(xval)
                    val = Lura.props_tx(propName, fluidName, Tval, xval);
                    return;
                end
                if isnan(Tval) || isnan(pval)
                    error('Lura:PropsDomainError', 'Lura.props 需传入 (T, p) 位置参数，或名值对 (''T'', T, ''p'', p) / (''T'', T, ''x'', x)。');
                end
            end

            pr = Lura.normalize_prop_name(propName);
            fl = Lura.normalize_fluid_name(fluidName);
            dom = Lura.fluid_domain(fl);

            if ~isscalar(Tval) || ~isreal(Tval) || ~isfinite(Tval) || Tval <= 0
                error('Lura:PropsDomainError', '温度 T 必须为大于 0 K 的有限实数，收到 T=%g。', Tval);
            end
            if ~isscalar(pval) || ~isreal(pval) || ~isfinite(pval) || pval <= 0
                error('Lura:PropsDomainError', '压力 p 必须为大于 0 Pa 的有限实数，收到 p=%g。', pval);
            end
            if Tval < dom.T_triple
                error('Lura:PropsDomainError', ...
                    '工质 %s 的温度 T=%g K 低于三相点 (%g K)，状态方程在固相/极低温区无效或发散，请保持 T >= %g K。', ...
                    fl, Tval, dom.T_triple, dom.T_triple);
            end
            if Tval > dom.T_max
                error('Lura:PropsDomainError', ...
                    '工质 %s 的温度 T=%g K 超出参考物性上限 (%g K)。', fl, Tval, dom.T_max);
            end
            if pval > dom.p_max
                error('Lura:PropsDomainError', ...
                    '工质 %s 的压力 p=%g Pa 超出参考物性上限 (%g MPa)。', fl, pval, dom.p_max / 1e6);
            end

            env = jsondecode(Lura.abi_json('props_tp', pr, fl, Tval, pval));
            if ~isfield(env, 'ok') || ~env.ok
                error('Lura:PropsError', 'ESML 单相物性查询失败：%s', Lura.to_json(env));
            end
            val = double(env.value);
            if ~isfinite(val)
                error('Lura:PropsDomainError', '物性内核返回非有限值：%g（prop=%s, fluid=%s, T=%g, p=%g）。', ...
                    val, pr, fl, Tval, pval);
            end
        end

        function val = props_tx(propName, fluidName, T, x)
            % 两相饱和热物性查表 (T [K], x in [0,1])，对应 esml_public_props_tx（内置 6 种参考工质，含三相点与临界点护栏）
            pr = Lura.normalize_prop_name(propName);
            fl = Lura.normalize_fluid_name(fluidName);
            dom = Lura.fluid_domain(fl);

            Tval = double(T);
            xval = double(x);
            if ~isscalar(Tval) || ~isreal(Tval) || ~isfinite(Tval) || Tval <= 0
                error('Lura:PropsDomainError', '饱和温度 T 必须为大于 0 K 的有限实数，收到 T=%g。', Tval);
            end
            if ~isscalar(xval) || ~isreal(xval) || ~isfinite(xval) || xval < 0.0 || xval > 1.0
                error('Lura:PropsDomainError', '两相干度 x 必须在 [0, 1] 闭区间内，收到 x=%g。', xval);
            end
            if Tval < dom.T_triple || Tval >= dom.T_crit
                error('Lura:PropsDomainError', ...
                    '工质 %s 两相饱和温度 T=%g K 超出两相区 [%g K, %g K)，请调整至三相点与临界点之间。', ...
                    fl, Tval, dom.T_triple, dom.T_crit);
            end

            env = jsondecode(Lura.abi_json('props_tx', pr, fl, Tval, xval));
            if ~isfield(env, 'ok') || ~env.ok
                error('Lura:PropsError', 'ESML 两相物性查询失败：%s', Lura.to_json(env));
            end
            val = double(env.value);
            if ~isfinite(val)
                error('Lura:PropsDomainError', '两相物性内核返回非有限值：%g（prop=%s, fluid=%s, T=%g, x=%g）。', ...
                    val, pr, fl, Tval, xval);
            end
        end

        function expr = props_expr(propName, fluidName, varargin)
            % 拼装规范 ESML 方程内符号物性函数调用串（如 props.tp_water_h(T_sol, p) 或 props.tx_water_h(T_sat, x)）
            pr = Lura.normalize_prop_name(propName);
            fl = Lura.normalize_fluid_name(fluidName);
            Lura.fluid_domain(fl);

            if numel(varargin) == 2
                if isnumeric(varargin{1}), tExpr = sprintf('%.15g', double(varargin{1})); else, tExpr = strtrim(char(varargin{1})); end
                if isnumeric(varargin{2}), pExpr = sprintf('%.15g', double(varargin{2})); else, pExpr = strtrim(char(varargin{2})); end
                if isempty(tExpr) || isempty(pExpr)
                    error('Lura:PropsDomainError', 'props_expr 位置参数 (T, p) 不可为空。');
                end
                expr = sprintf('props.tp_%s_%s(%s, %s)', fl, pr, tExpr, pExpr);
                return;
            end

            p = inputParser;
            addParameter(p, 'T', '', @(x) ischar(x) || isstring(x) || isnumeric(x));
            addParameter(p, 'p', '', @(x) ischar(x) || isstring(x) || isnumeric(x));
            addParameter(p, 'x', '', @(x) ischar(x) || isstring(x) || isnumeric(x));
            parse(p, varargin{:});

            tRaw = p.Results.T;
            pRaw = p.Results.p;
            xRaw = p.Results.x;
            if isnumeric(tRaw), tExpr = sprintf('%.15g', double(tRaw)); else, tExpr = strtrim(char(tRaw)); end
            if isnumeric(pRaw), pExpr = sprintf('%.15g', double(pRaw)); else, pExpr = strtrim(char(pRaw)); end
            if isnumeric(xRaw), xExpr = sprintf('%.15g', double(xRaw)); else, xExpr = strtrim(char(xRaw)); end

            if isempty(tExpr)
                error('Lura:PropsDomainError', 'props_expr 必须提供温度表达式参数 ''T''。');
            end
            if ~isempty(pExpr) && ~isempty(xExpr)
                error('Lura:PropsDomainError', 'props_expr 不可同时指定 ''p'' 与 ''x''。');
            end
            if ~isempty(xExpr)
                expr = sprintf('props.tx_%s_%s(%s, %s)', fl, pr, tExpr, xExpr);
            elseif ~isempty(pExpr)
                expr = sprintf('props.tp_%s_%s(%s, %s)', fl, pr, tExpr, pExpr);
            else
                error('Lura:PropsDomainError', 'props_expr 必须提供压力 ''p'' 或干度 ''x''。');
            end
        end

        function sol = run_remote(src, hostUrl, taskName, apiKey, timeoutSec)
            % 通过标准 REST /v1/jobs 协议向 ESML_SERVER_URL 提交远端求解任务
            if nargin < 2, hostUrl = ''; end
            if nargin < 3, taskName = ''; end
            if nargin < 4, apiKey = ''; end
            if nargin < 5, timeoutSec = 60; end
            Lura.assert_web_http_available();
            base = Lura.resolve_host(hostUrl);
            payload = struct('source_esml', char(src), 'filename', 'model.esml');
            if ~isempty(char(taskName))
                payload.task = char(taskName);
            end
            sol = Lura.submit_remote_payload(base, payload, apiKey, timeoutSec);
        end

        function destDir = library_fetch(version, varargin)
            % 从官方发布源下载 esml-libraries-<version>.tar.gz 并按 SHA256SUMS/SHA256SUMS.txt 校验后解压至用户缓存目录
            if nargin < 1 || isempty(version), version = Lura.EsmlSpecVersion; end
            version = char(version);
            p = inputParser;
            addParameter(p, 'repo', 'ai4energy/esml-libraries', @(x) ischar(x) || isstring(x));
            addParameter(p, 'mirror_url', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'cache_dir', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'force', false, @islogical);
            parse(p, varargin{:});

            baseDir = char(p.Results.cache_dir);
            if isempty(baseDir)
                baseDir = Lura.library_default_cache_base();
            end
            destDir = fullfile(baseDir, version);
            if isfile(fullfile(destDir, 'catalog.json')) && ~p.Results.force
                return;
            end
            if ~exist(baseDir, 'dir'), mkdir(baseDir); end

            archiveName = sprintf('esml-libraries-%s.tar.gz', version);
            if startsWith(version, 'v')
                tag = version;
            else
                tag = ['v' version];
            end
            bases = {};
            if ~isempty(char(p.Results.mirror_url))
                mUrl = char(p.Results.mirror_url);
                while endsWith(mUrl, '/'), mUrl = mUrl(1:end-1); end
                bases{end+1} = mUrl;
            else
                bases = Lura.esml_distribution_bases('libraries');
            end
            bases{end+1} = sprintf('https://github.com/%s/releases/download/%s', char(p.Results.repo), tag);

            tmpTar = fullfile(baseDir, ['.' archiveName '.tmp']);
            tmpExtract = fullfile(baseDir, ['.extract-' version '.tmp']);
            lastErr = '';
            sumNames = {'SHA256SUMS', 'SHA256SUMS.txt'};
            for k = 1:numel(bases)
                expectedSha = '';
                for si = 1:numel(sumNames)
                    try
                        sumsTxt = Lura.read_url_text([bases{k} '/' sumNames{si}], 20);
                        lines = Lura.str_splitlines(char(sumsTxt));
                        foundSum = false;
                        for li = 1:numel(lines)
                            parts = strsplit(strtrim(lines{li}));
                            if numel(parts) >= 2 && strcmp(regexprep(parts{2}, '^\*', ''), archiveName)
                                expectedSha = lower(parts{1});
                                foundSum = true;
                                break;
                            end
                        end
                        if foundSum
                            break;
                        end
                    catch
                        % 尝试备用校验清单文件名
                    end
                end

                try
                    Lura.download_file(tmpTar, [bases{k} '/' archiveName], 120);
                    if ~isempty(expectedSha)
                        gotSha = lower(Lura.sha256_file(tmpTar));
                        if ~strcmp(gotSha, expectedSha)
                            error('Lura:ChecksumMismatch', ...
                                '[LURA-LIB-004] 社区库归档 %s SHA-256 校验失败：期望 %s，实际 %s。', ...
                                archiveName, expectedSha, gotSha);
                        end
                    end
                    if exist(tmpExtract, 'dir'), rmdir(tmpExtract, 's'); end
                    mkdir(tmpExtract);
                    Lura.extract_tar_gz(tmpTar, tmpExtract);
                    extractedRoot = tmpExtract;
                    if ~isfile(fullfile(extractedRoot, 'catalog.json'))
                        listing = dir(tmpExtract);
                        for di = 1:numel(listing)
                            if listing(di).isdir && ~strcmp(listing(di).name, '.') && ~strcmp(listing(di).name, '..')
                                cand = fullfile(tmpExtract, listing(di).name);
                                if isfile(fullfile(cand, 'catalog.json'))
                                    extractedRoot = cand;
                                    break;
                                end
                            end
                        end
                    end
                    if ~isfile(fullfile(extractedRoot, 'catalog.json'))
                        error('Lura:LibraryNotFound', '[LURA-LIB-001] 下载归档缺少 catalog.json。');
                    end
                    if exist(destDir, 'dir'), rmdir(destDir, 's'); end
                    movefile(extractedRoot, destDir);
                    if exist(tmpExtract, 'dir'), rmdir(tmpExtract, 's'); end
                    if isfile(tmpTar), delete(tmpTar); end
                    return;
                catch ME
                    lastErr = ME.message;
                    if isfile(tmpTar), delete(tmpTar); end
                    if exist(tmpExtract, 'dir'), rmdir(tmpExtract, 's'); end
                end
            end
            error('Lura:LibraryNotFound', ...
                '[LURA-LIB-001] 无法下载 Ai4Energy ESML 社区标准库 %s：%s（离线环境请设置 ESML_LIBRARY_PATH）。', ...
                archiveName, lastErr);
        end

        function hits = library_search(query, varargin)
            % 按关键词、学科、分级、域检索 Ai4Energy ESML 标准组件库
            if nargin < 1, query = ''; end
            query = lower(strtrim(char(query)));
            p = inputParser;
            addParameter(p, 'discipline', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'tier', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'domain', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'root', '', @(x) ischar(x) || isstring(x) || iscell(x));
            addParameter(p, 'version', Lura.EsmlSpecVersion, @(x) ischar(x) || isstring(x));
            parse(p, varargin{:});

            discF = lower(strtrim(char(p.Results.discipline)));
            tierF = lower(strtrim(char(p.Results.tier)));
            domF = lower(strtrim(char(p.Results.domain)));

            [entries, ~] = Lura.library_collect_entries(p.Results.root, char(p.Results.version));
            hits = {};
            for i = 1:numel(entries)
                rec = entries{i};
                if ~isempty(discF) && ~strcmpi(rec.discipline, discF), continue; end
                if ~isempty(tierF) && ~strcmpi(rec.tier, tierF), continue; end
                if ~isempty(domF) && ~strcmpi(rec.domain, domF), continue; end
                if ~isempty(query)
                    hay = lower(strjoin({ ...
                        char(rec.component_id), char(rec.model_name), char(rec.domain), ...
                        char(rec.discipline), char(rec.display_name), char(rec.short_desc), ...
                        char(rec.description), char(rec.tag_prefix), char(rec.icon_key) ...
                    }, ' '));
                    if ~Lura.str_contains(hay, query), continue; end
                end
                hits{end+1} = rec; %#ok<AGROW>
            end
        end

        function comp = library_from_document(src, varargin)
            % 从内存 ESML 源码构造标准库组件结构体（运行时自动检测变量规模与工质）
            p = inputParser;
            addParameter(p, 'component_id', 'custom/inline:InlineModel', @(x) ischar(x) || isstring(x));
            addParameter(p, 'domain', '00-core', @(x) ischar(x) || isstring(x));
            addParameter(p, 'discipline', 'core', @(x) ischar(x) || isstring(x));
            addParameter(p, 'tier', 'community', @(x) ischar(x) || isstring(x));
            addParameter(p, 'model_name', 'InlineModel', @(x) ischar(x) || isstring(x));
            parse(p, varargin{:});

            docText = char(src);
            fls = Lura.extract_fluids_from_source(docText);
            comp = struct( ...
                'component_id', char(p.Results.component_id), ...
                'domain', char(p.Results.domain), ...
                'discipline', char(p.Results.discipline), ...
                'tier', char(p.Results.tier), ...
                'model_name', char(p.Results.model_name), ...
                'root', '', ...
                'esml_path', '', ...
                'xml_path', '', ...
                'document', docText, ...
                'visual', struct(), ...
                'params', {{}}, ...
                'param_defaults', struct(), ...
                'tasks', {{}}, ...
                'variables', NaN, ...
                'decisions', NaN, ...
                'fluids', {fls}, ...
                'execution_profile', '', ...
                'is_encrypted', false, ...
                'esmlx_bytes', uint8([]), ...
                'metadata', struct());
        end

        function comp = library_load(componentId, varargin)
            % 按 component_id 加载标准库组件（返回含 document / visual / params / tasks 的结构体）
            cid = strtrim(char(componentId));
            p = inputParser;
            addParameter(p, 'root', '', @(x) ischar(x) || isstring(x) || iscell(x));
            addParameter(p, 'version', Lura.EsmlSpecVersion, @(x) ischar(x) || isstring(x));
            parse(p, varargin{:});

            if endsWith(cid, '.esmlx')
                if ~isfile(cid)
                    error('Lura:LibraryNotFound', '[LURA-LIB-001] 未找到加密模型包文件：%s', cid);
                end
                fid = fopen(cid, 'rb');
                if fid < 0
                    error('Lura:FileReadError', '[LURA-LIB-001] 无法读取加密模型包文件：%s', cid);
                end
                cClose = onCleanup(@() fclose(fid)); %#ok<NASGU>
                rawBytes = fread(fid, Inf, '*uint8');
                [~, stem] = fileparts(cid);
                comp = struct( ...
                    'component_id', ['commercial/encrypted/' stem ':' stem], ...
                    'domain', 'commercial', ...
                    'discipline', 'core', ...
                    'tier', 'pro', ...
                    'model_name', stem, ...
                    'root', '', ...
                    'esml_path', cid, ...
                    'xml_path', '', ...
                    'document', '', ...
                    'visual', struct(), ...
                    'params', {{}}, ...
                    'param_defaults', struct(), ...
                    'tasks', {{}}, ...
                    'variables', NaN, ...
                    'decisions', 0, ...
                    'fluids', {{}}, ...
                    'execution_profile', 'remote_required', ...
                    'is_encrypted', true, ...
                    'esmlx_bytes', rawBytes, ...
                    'metadata', struct());
                return;
            end

            [entries, roots] = Lura.library_collect_entries(p.Results.root, char(p.Results.version));
            found = [];
            for i = 1:numel(entries)
                if strcmp(entries{i}.component_id, cid)
                    found = entries{i};
                    break;
                end
            end
            if isempty(found)
                error('Lura:LibraryNotFound', ...
                    '[LURA-LIB-001] 在标准库根目录 [%s] 中未找到组件 "%s"。请使用 Lura.library_search() 或 Lura.library_fetch(''%s'')。', ...
                    strjoin(roots, ', '), cid, char(p.Results.version));
            end

            esmlAbs = fullfile(found.root, found.esml_path);
            if ~isfile(esmlAbs)
                error('Lura:LibraryNotFound', '[LURA-LIB-001] 组件 %s 的源文件不存在：%s', cid, esmlAbs);
            end
            xmlAbs = '';
            if isfield(found, 'xml_path') && ~isempty(found.xml_path)
                candXml = fullfile(found.root, found.xml_path);
                if isfile(candXml), xmlAbs = candXml; end
            end

            docText = fileread(esmlAbs);
            visStruct = found.visual_raw;
            pdefs = struct();
            if isfield(found, 'param_defaults') && isstruct(found.param_defaults)
                pdefs = found.param_defaults;
            end
            paramsCell = {};
            if isstruct(visStruct) && isfield(visStruct, 'params') && ~isempty(visStruct.params)
                rawP = visStruct.params;
                for pi = 1:numel(rawP)
                    if iscell(rawP), item = rawP{pi}; else, item = rawP(pi); end
                    if isfield(item, 'esml_ref')
                        refKey = char(item.esml_ref);
                        if isfield(pdefs, refKey)
                            item.default = pdefs.(refKey);
                        else
                            mangledKey = Lura.make_valid_name(refKey);
                            if isfield(pdefs, mangledKey)
                                item.default = pdefs.(mangledKey);
                            end
                        end
                    end
                    paramsCell{end+1} = item; %#ok<AGROW>
                end
            end

            tasksCell = {};
            if isfield(found, 'tasks') && ~isempty(found.tasks)
                rawT = found.tasks;
                for ti = 1:numel(rawT)
                    if iscell(rawT), tasksCell{end+1} = rawT{ti}; else, tasksCell{end+1} = rawT(ti); end %#ok<AGROW>
                end
            end

            fls = {};
            if isfield(found, 'fluids') && ~isempty(found.fluids)
                if iscell(found.fluids)
                    fls = found.fluids;
                elseif isstring(found.fluids)
                    fls = cellstr(found.fluids);
                elseif ischar(found.fluids)
                    fls = {found.fluids};
                end
            end
            if isempty(fls)
                fls = Lura.extract_fluids_from_source(docText);
            end

            nVars = NaN;
            if isfield(found, 'variables') && isnumeric(found.variables) && ~isempty(found.variables)
                nVars = double(found.variables);
            end
            nDecs = 0;
            if isfield(found, 'decisions') && isnumeric(found.decisions) && ~isempty(found.decisions)
                nDecs = double(found.decisions);
            end

            comp = struct( ...
                'component_id', cid, ...
                'domain', char(found.domain), ...
                'discipline', char(found.discipline), ...
                'tier', char(found.tier), ...
                'model_name', char(found.model_name), ...
                'root', char(found.root), ...
                'esml_path', esmlAbs, ...
                'xml_path', xmlAbs, ...
                'document', docText, ...
                'visual', visStruct, ...
                'params', {paramsCell}, ...
                'param_defaults', pdefs, ...
                'tasks', {tasksCell}, ...
                'variables', nVars, ...
                'decisions', nDecs, ...
                'fluids', {fls}, ...
                'execution_profile', char(found.execution_profile), ...
                'is_encrypted', false, ...
                'esmlx_bytes', uint8([]), ...
                'metadata', found);
        end

        function esmlText = library_to_esml(comp)
            % 导出标准库组件的规范 ESML-T v3.0.1 源码（严禁明文导出 .esmlx）
            if isfield(comp, 'is_encrypted') && comp.is_encrypted
                error('Lura:EncryptedPackage', ...
                    '[LURA-LIB-003] 加密模型包（.esmlx）不提供客户端明文导出，请联系 mingtao@xjtu.edu.cn。');
            end
            esmlText = Lura.fmt_esml(comp.document, false);
        end

        function xmlText = library_to_xml(comp)
            % 导出标准库组件的规范 ESML v3.0.1 XML（严禁明文导出 .esmlx）
            if isfield(comp, 'is_encrypted') && comp.is_encrypted
                error('Lura:EncryptedPackage', ...
                    '[LURA-LIB-003] 加密模型包（.esmlx）不提供客户端明文 XML 导出，请联系 mingtao@xjtu.edu.cn。');
            end
            xmlText = Lura.fmt_esml(comp.document, true);
        end

        function library_to_esmlx(comp, varargin) %#ok<INUSD>
            % 标准库组件 .esmlx 加密导出占位（商业版与旗舰内核专属功能）
            error('Lura:EncryptedPackage', ...
                ['[LURA-LIB-003] .esmlx 加密模型封装与纯内存解密直算仅面向 Ai4Energy 商业版及旗舰求解内核提供。' ...
                 '详情请参阅 RUNTIME_LICENSE.md 或联系 mingtao@xjtu.edu.cn。']);
        end

        function report = library_check(comp, varargin)
            % 校验标准库组件源码（本地运行前校验运行库 SHA-256；拒绝本地校验 .esmlx）
            if isfield(comp, 'is_encrypted') && comp.is_encrypted
                error('Lura:EncryptedPackage', ...
                    '[LURA-LIB-003] 加密模型包（.esmlx）需商业求解内核在内存中解密直算，不支持本地明文校验。');
            end
            p = inputParser;
            addParameter(p, 'expected_sha256', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'verify_runtime', true, @islogical);
            parse(p, varargin{:});
            if p.Results.verify_runtime
                Lura.verify_runtime_sha256(char(p.Results.expected_sha256));
            end
            report = Lura.check_esml(comp.document);
        end

        function sol = library_run(comp, taskName, backend, varargin)
            % 按统一双后端路由规则执行标准库组件（auto / local / remote）
            if nargin < 2, taskName = ''; end
            if nargin < 3 || isempty(backend), backend = 'auto'; end
            taskName = char(taskName);
            mode = lower(strtrim(char(backend)));
            if ~any(strcmp(mode, {'auto', 'local', 'remote'}))
                error('Lura:InvalidBackend', '不支持的 backend=%s，可选 auto / local / remote。', mode);
            end
            p = inputParser;
            addParameter(p, 'host', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'server', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'api_key', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'timeout', 60, @isnumeric);
            addParameter(p, 'verify_runtime', true, @islogical);
            addParameter(p, 'expected_sha256', '', @(x) ischar(x) || isstring(x));
            parse(p, varargin{:});

            if isempty(taskName) && isfield(comp, 'tasks') && ~isempty(comp.tasks)
                firstTask = comp.tasks{1};
                if isstruct(firstTask) && isfield(firstTask, 'name')
                    taskName = char(firstTask.name);
                end
            end

            remoteHost = strtrim(char(p.Results.host));
            if isempty(remoteHost), remoteHost = strtrim(char(p.Results.server)); end
            if isempty(remoteHost), remoteHost = strtrim(getenv('ESML_SERVER_URL')); end
            apiKey = strtrim(char(p.Results.api_key));
            if isempty(apiKey), apiKey = strtrim(getenv('ESML_API_KEY')); end

            % 规则 1：加密 .esmlx 必须远端，严禁本地执行
            if isfield(comp, 'is_encrypted') && comp.is_encrypted
                if strcmp(mode, 'local')
                    error('Lura:EncryptedPackage', ...
                        '[LURA-LIB-003] 组件 %s 为加密模型包（.esmlx），需商业求解内核在内存中解密直算，严禁本地社区运行库解密或执行。', ...
                        comp.component_id);
                end
                if isempty(remoteHost)
                    if strcmp(mode, 'remote')
                        error('Lura:RemoteNotConfigured', ...
                            '[LURA-LIB-005] 远端求解服务未配置，请设置环境变量 ESML_SERVER_URL 与 ESML_API_KEY。');
                    else
                        error('Lura:EncryptedPackage', ...
                            '[LURA-LIB-003] 加密模型包 %s 需商业内核远端执行，请配置 ESML_SERVER_URL 或联系 mingtao@xjtu.edu.cn。', ...
                            comp.component_id);
                    end
                end
                b64 = Lura.base64_encode_bytes(comp.esmlx_bytes);
                base = Lura.resolve_host(remoteHost);
                [~, fname, fext] = fileparts(comp.esml_path);
                if isempty(fname), fname = 'encrypted_model'; end
                if isempty(fext), fext = '.esmlx'; end
                payload = struct('source_esmlx_b64', b64, 'filename', [fname fext]);
                if ~isempty(taskName), payload.task = taskName; end
                sol = Lura.submit_remote_payload(base, payload, apiKey, p.Results.timeout);
                return;
            end

            if strcmp(mode, 'remote')
                if isempty(remoteHost)
                    error('Lura:RemoteNotConfigured', ...
                        '[LURA-LIB-005] 已指定 backend=''remote''，但未配置 ESML_SERVER_URL 与 ESML_API_KEY。');
                end
                sol = Lura.run_remote(comp.document, remoteHost, taskName, apiKey, p.Results.timeout);
                return;
            end

            % 本地运行前校验运行库 SHA-256
            if p.Results.verify_runtime
                Lura.verify_runtime_sha256(char(p.Results.expected_sha256));
            end

            allowed = Lura.allowed_fluids();
            nVars = comp.variables;
            nDecs = comp.decisions;
            needVars = isempty(nVars) || isnan(nVars);
            needDecs = isempty(nDecs) || isnan(nDecs);
            if needVars || needDecs
                chk = Lura.library_check(comp, 'verify_runtime', false);
                if needVars
                    if isfield(chk, 'variables') && isnumeric(chk.variables) && ~isempty(chk.variables)
                        nVars = double(chk.variables);
                    elseif isfield(chk, 'message')
                        tokV = regexp(char(chk.message), 'variable count\s*\((\d+)\)', 'tokens', 'once');
                        if ~isempty(tokV)
                            nVars = str2double(tokV{1});
                        else
                            nVars = numel(regexp(comp.document, '(?m)^\s*(?:decision\s+|state\s+)?var\b'));
                        end
                    else
                        nVars = 257;
                    end
                end
                if needDecs
                    if isfield(chk, 'decisions') && isnumeric(chk.decisions) && ~isempty(chk.decisions)
                        nDecs = double(chk.decisions);
                    else
                        decCnt = numel(regexp(comp.document, '(?m)^\s*decision\s+var\b'));
                        hasOpt = ~isempty(regexp(comp.document, '(?m)^\s*task\s+[A-Za-z_][A-Za-z0-9_]*\s*:\s*optimize\b', 'once'));
                        if hasOpt && decCnt == 0
                            nDecs = 33;
                        else
                            nDecs = decCnt;
                        end
                    end
                end
            end

            compFluids = {};
            if isfield(comp, 'fluids') && ~isempty(comp.fluids)
                compFluids = comp.fluids;
            elseif isfield(comp, 'document') && ~isempty(comp.document)
                compFluids = Lura.extract_fluids_from_source(comp.document);
            end
            badFluids = {};
            for fi = 1:numel(compFluids)
                if ~any(strcmpi(compFluids{fi}, allowed))
                    badFluids{end+1} = compFluids{fi}; %#ok<AGROW>
                end
            end

            localOk = (nVars <= 256) && (nDecs <= 32) && isempty(badFluids) && ...
                ~strcmp(comp.execution_profile, 'remote_required');

            if localOk
                sol = Lura.run_local(comp.document, taskName);
                sol.backend = 'local';
                return;
            end

            if strcmp(mode, 'auto') && ~isempty(remoteHost)
                sol = Lura.run_remote(comp.document, remoteHost, taskName, apiKey, p.Results.timeout);
                return;
            end

            error('Lura:CommunityLimitExceeded', ...
                ['[LURA-LIB-002] 组件 %s 超出社区版规模或工质限制（变量=%g/256，决策变量=%g/32，不支持工质=[%s]）。' ...
                 '请设置 ESML_SERVER_URL 路由至远端求解服务，或联系 Ai4Energy 获取商业授权（mingtao@xjtu.edu.cn）。'], ...
                comp.component_id, nVars, nDecs, strjoin(badFluids, ', '));
        end

        function actual = verify_runtime_sha256(expectedSha)
            % 校验本地社区运行库 SHA-256 指纹，不符时抛出 [LURA-LIB-004]
            if nargin < 1, expectedSha = ''; end
            expected = lower(strtrim(char(expectedSha)));
            if isempty(expected)
                expected = lower(strtrim(getenv('ESML_PUBLIC_SHA256')));
            end
            if isempty(expected)
                expected = Lura.default_platform_sha256();
                if isempty(expected)
                    error('Lura:RuntimeChecksum', ...
                        '[LURA-LIB-004] 当前平台暂无官方社区运行库，请设置 ESML_PUBLIC_SHA256 与 ESML_PUBLIC_LIB 或使用远端模式。');
                end
            end
            libPath = Lura.resolve_lib_path();
            if isempty(libPath) || ~isfile(libPath)
                error('Lura:RuntimeChecksum', ...
                    '[LURA-LIB-004] 未找到本地 ESML 社区运行库，请执行 Lura.install_runtime() 重新安装。');
            end
            actual = lower(Lura.sha256_file(libPath));
            if ~strcmp(actual, expected)
                error('Lura:RuntimeChecksum', ...
                    '[LURA-LIB-004] 本地运行库 %s 的 SHA-256 校验和不符：期望 %s，实际 %s。请重新安装运行库。', ...
                    libPath, expected, actual);
            end
        end

        function libPath = resolve_lib_path()
            % 查找顺序：ESML_PUBLIC_LIB -> ESML_LIB -> deps/ -> runtime_cache_dir()；带版本-日期标签的官方文件名优先，兼容旧文件名
            rootDir = fileparts(mfilename('fullpath'));
            libPath = strtrim(getenv('ESML_PUBLIC_LIB'));
            if isempty(libPath), libPath = strtrim(getenv('ESML_LIB')); end
            if ~isempty(libPath), return; end
            if ispc
                legacyName = 'esml_public.dll';
            elseif Lura.is_mac()
                legacyName = 'libesml_public.dylib';
            else
                legacyName = 'libesml_public.so';
            end
            cacheDir = Lura.runtime_cache_dir();
            names = {Lura.runtime_filename(), legacyName};
            for k = 1:numel(names)
                cands = {fullfile(rootDir, 'deps', names{k}), fullfile(cacheDir, names{k})};
                for j = 1:numel(cands)
                    if isfile(cands{j})
                        libPath = cands{j};
                        return;
                    end
                end
            end
            libPath = fullfile(cacheDir, Lura.runtime_filename());
        end

        function hexStr = sha256_file(filePath)
            % 计算本地文件 SHA-256 十六进制摘要（无 Java 硬依赖，五级按序回退）：
            %   1) hash('sha256', ...)（GNU Octave 原生）
            %   2) java.security.MessageDigest（MATLAB 且 JVM 可用）
            %   3) EsmlBridge.sha256_file（MWORKS.Syslab jeval/jcall）
            %   4) bridges/esml_bridge.py（Python 标准库 hashlib）
            %   5) certutil -hashfile（Windows）/ sha256sum / shasum（Unix/macOS）
            fp = char(filePath);
            if ~isfile(fp)
                error('Lura:FileReadError', '无法读取文件计算 SHA-256：%s', fp);
            end

            % 1) GNU Octave 原生 hash('sha256', ...)
            if exist('hash', 'builtin') > 0 || (Lura.is_octave() && exist('hash') > 0)
                try
                    fid = fopen(fp, 'rb');
                    if fid >= 0
                        c = onCleanup(@() fclose(fid)); %#ok<NASGU>
                        raw = fread(fid, Inf, '*uint8');
                        if isempty(raw)
                            cand = lower(strtrim(char(hash('sha256', ''))));
                        else
                            cand = lower(strtrim(char(hash('sha256', char(raw(:).')))));
                        end
                        if Lura.is_hex_sha256(cand)
                            hexStr = cand;
                            return;
                        end
                    end
                catch
                    % 回退下一实现
                end
            end

            % 2) MATLAB Java MessageDigest（仅当 JVM 可用时尝试）
            try
                hasJvm = false;
                if ~Lura.is_octave() && (exist('usejava', 'builtin') > 0 || exist('usejava', 'file') > 0)
                    hasJvm = logical(usejava('jvm'));
                end
                if hasJvm
                    md = java.security.MessageDigest.getInstance('SHA-256');
                    fid = fopen(fp, 'rb');
                    if fid >= 0
                        c = onCleanup(@() fclose(fid)); %#ok<NASGU>
                        while ~feof(fid)
                            chunk = fread(fid, 65536, '*uint8');
                            if ~isempty(chunk)
                                md.update(chunk);
                            end
                        end
                        digest = typecast(md.digest(), 'uint8');
                        cand = lower(reshape(dec2hex(digest, 2).', 1, []));
                        if Lura.is_hex_sha256(cand)
                            hexStr = cand;
                            return;
                        end
                    end
                end
            catch
                % 无 Java 或运行环境不支持时回退
            end

            % 3) MWORKS.Syslab Julia 桥（EsmlBridge.sha256_file）
            if Lura.has_syslab_bridge()
                try
                    Lura.ensure_syslab_bridge('');
                    jv = jcall('-return', 'uint8', 'EsmlBridge.sha256_file_bytes', ...
                        Julia(Lura.utf8_raw_bytes(fp), 'Vector{UInt8}'));
                    cand = lower(strtrim(Lura.decode_syslab_bytes(jv)));
                    if Lura.is_hex_sha256(cand)
                        hexStr = cand;
                        return;
                    end
                catch
                    % 回退 Python 桥
                end
            end

            % 4) Python 标准库桥（bridges/esml_bridge.py，无需运行库即可执行 sha256_file）
            try
                cand = lower(strtrim(Lura.abi_call_python('sha256_file', fp)));
                if Lura.is_hex_sha256(cand)
                    hexStr = cand;
                    return;
                end
            catch
                % 回退系统命令
            end

            % 5) 操作系统外部命令兜底（Windows certutil / Unix sha256sum / shasum）
            if ispc
                [st, out] = system(sprintf('certutil -hashfile %s SHA256', Lura.shell_quote(fp)));
                if st == 0
                    lines = Lura.str_splitlines(out);
                    for li = 1:numel(lines)
                        compact = lower(regexprep(lines{li}, '\s+', ''));
                        if Lura.is_hex_sha256(compact)
                            hexStr = compact;
                            return;
                        end
                    end
                end
            else
                cmds = { ...
                    sprintf('sha256sum %s', Lura.shell_quote(fp)), ...
                    sprintf('shasum -a 256 %s', Lura.shell_quote(fp))};
                for ci = 1:numel(cmds)
                    [st, out] = system(cmds{ci});
                    if st == 0
                        tok = regexp(strtrim(out), '^([0-9A-Fa-f]{64})\b', 'tokens', 'once');
                        if ~isempty(tok)
                            hexStr = lower(tok{1});
                            return;
                        end
                    end
                end
            end

            error('Lura:Sha256Unavailable', ...
                '无法计算文件 %s 的 SHA-256（已依次尝试 hash / Java / EsmlBridge.jl / esml_bridge.py / certutil / sha256sum）。', fp);
        end

        function baseDir = library_default_cache_base()
            % 返回标准组件库默认缓存根目录（无 Java 硬依赖：按序回退 ESML_CACHE_DIR -> LOCALAPPDATA/USERPROFILE/HOME -> tempdir()）
            envCache = strtrim(getenv('ESML_CACHE_DIR'));
            if ~isempty(envCache)
                baseDir = fullfile(envCache, 'libraries');
                return;
            end
            if ispc
                localApp = strtrim(getenv('LOCALAPPDATA'));
                if ~isempty(localApp)
                    baseDir = fullfile(localApp, 'esml', 'libraries');
                    return;
                end
            end
            homeDir = Lura.user_home_dir();
            if ~isempty(homeDir)
                baseDir = fullfile(homeDir, '.cache', 'esml', 'libraries');
            else
                baseDir = fullfile(tempdir(), 'esml-cache', 'libraries');
            end
        end

        function [entries, roots] = library_collect_entries(explicitRoot, version)
            % 扫描显式根目录、ESML_LIBRARY_PATH 与本地缓存目录，聚合 catalog.json 与 3NF v2 视觉绑定
            roots = {};
            searched = {};
            if ~isempty(explicitRoot)
                if iscell(explicitRoot)
                    rawList = explicitRoot;
                else
                    rawList = {char(explicitRoot)};
                end
                for i = 1:numel(rawList)
                    rp = strtrim(char(rawList{i}));
                    searched{end+1} = rp; %#ok<AGROW>
                    if isfile(fullfile(rp, 'catalog.json'))
                        roots{end+1} = rp; %#ok<AGROW>
                    end
                end
            else
                envP = strtrim(getenv('ESML_LIBRARY_PATH'));
                if ~isempty(envP)
                    sep = ':';
                    if ispc, sep = ';'; end
                    parts = strsplit(envP, sep);
                    for i = 1:numel(parts)
                        rp = strtrim(parts{i});
                        if isempty(rp), continue; end
                        searched{end+1} = rp; %#ok<AGROW>
                        if isfile(fullfile(rp, 'catalog.json'))
                            roots{end+1} = rp; %#ok<AGROW>
                        end
                    end
                end
                cacheDir = fullfile(Lura.library_default_cache_base(), version);
                searched{end+1} = cacheDir;
                if isfile(fullfile(cacheDir, 'catalog.json')) && ~any(strcmp(roots, cacheDir))
                    roots{end+1} = cacheDir;
                end
            end

            if isempty(roots)
                error('Lura:LibraryNotFound', ...
                    '[LURA-LIB-001] 未找到包含 catalog.json 的 ESML 标准库根目录（已检查：[%s]）。请执行 Lura.library_fetch(''%s'') 或设置 ESML_LIBRARY_PATH。', ...
                    strjoin(searched, ', '), version);
            end

            entries = {};
            seenKeys = {};
            seenRoots = {};
            for ri = 1:numel(roots)
                rdir = roots{ri};
                catData = jsondecode(fileread(fullfile(rdir, 'catalog.json')));
                visKeys = {};
                visVals = {};
                dlist = dir(rdir);
                for di = 1:numel(dlist)
                    if dlist(di).isdir && ~isempty(regexp(dlist(di).name, '^[0-9]{2}-', 'once'))
                        vf = fullfile(rdir, dlist(di).name, 'visual-3nf.json');
                        if isfile(vf)
                            vd = jsondecode(fileread(vf));
                            if isfield(vd, 'bindings')
                                bs = vd.bindings;
                                for bi = 1:numel(bs)
                                    if iscell(bs), b = bs{bi}; else, b = bs(bi); end
                                    if isfield(b, 'component_id')
                                        vKey = char(b.component_id);
                                        vIdx = find(strcmp(visKeys, vKey), 1);
                                        if isempty(vIdx)
                                            visKeys{end+1} = vKey; %#ok<AGROW>
                                            visVals{end+1} = b; %#ok<AGROW>
                                        else
                                            visVals{vIdx} = b;
                                        end
                                    end
                                end
                            end
                        end
                    end
                end

                if ~isfield(catData, 'components') || isempty(catData.components)
                    continue;
                end
                comps = catData.components;
                for ci = 1:numel(comps)
                    if iscell(comps), c = comps{ci}; else, c = comps(ci); end
                    cid = char(c.component_id);
                    seenIdx = find(strcmp(seenKeys, cid), 1);
                    if ~isempty(seenIdx)
                        warning('Lura:DuplicateComponent', ...
                            '检测到重复组件 %s：优先使用 %s 中的定义，忽略 %s 中的同名组件。', ...
                            cid, seenRoots{seenIdx}, rdir);
                        continue;
                    end
                    seenKeys{end+1} = cid; %#ok<AGROW>
                    seenRoots{end+1} = rdir; %#ok<AGROW>
                    c.root = rdir;
                    visIdx = find(strcmp(visKeys, cid), 1);
                    if ~isempty(visIdx)
                        vb = visVals{visIdx};
                        c.visual_raw = vb;
                        if isfield(vb, 'display_name') && ~isempty(vb.display_name)
                            c.display_name = char(vb.display_name);
                        else
                            c.display_name = char(c.model_name);
                        end
                        if isfield(vb, 'short_desc') && ~isempty(vb.short_desc)
                            c.short_desc = char(vb.short_desc);
                        else
                            c.short_desc = '';
                        end
                        if isfield(vb, 'tag_prefix') && ~isempty(vb.tag_prefix)
                            c.tag_prefix = char(vb.tag_prefix);
                        else
                            c.tag_prefix = '';
                        end
                        if isfield(vb, 'icon_key') && ~isempty(vb.icon_key)
                            c.icon_key = char(vb.icon_key);
                        else
                            c.icon_key = '';
                        end
                    else
                        c.visual_raw = struct();
                        c.display_name = char(c.model_name);
                        c.short_desc = '';
                        c.tag_prefix = '';
                        c.icon_key = '';
                    end
                    if ~isfield(c, 'description'), c.description = ''; end
                    if ~isfield(c, 'execution_profile'), c.execution_profile = ''; end
                    if ~isfield(c, 'variables'), c.variables = NaN; end
                    if ~isfield(c, 'decisions'), c.decisions = 0; end
                    entries{end+1} = c; %#ok<AGROW>
                end
            end
        end

        function sol = run_esml(sourceOrPath, varargin)
            % 直接运行手写或导出的 .esml / .esml.xml 文件或源码字符串（支持 'host' 或别名 'server'）
            p = inputParser;
            addParameter(p, 'task', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'remote', false, @islogical);
            addParameter(p, 'host', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'server', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'api_key', '', @(x) ischar(x) || isstring(x));
            addParameter(p, 'timeout', 60, @isnumeric);
            parse(p, varargin{:});

            txt = char(sourceOrPath);
            if ~Lura.str_contains(txt, newline) && isfile(txt)
                txt = Lura.read_utf8_file(txt);
            end
            if p.Results.remote
                rHost = strtrim(char(p.Results.host));
                if isempty(rHost), rHost = strtrim(char(p.Results.server)); end
                sol = Lura.run_remote(txt, rHost, p.Results.task, p.Results.api_key, p.Results.timeout);
            else
                sol = Lura.run_local(txt, p.Results.task);
            end
        end

        function u = normalize_unit(rawUnit)
            % 规范化常见工程单位写法（严格区分 SI 词头大小写，不将 m 折叠为 M）
            u = strtrim(char(rawUnit));
            if isempty(u), return; end
            switch u
                case {'°C', '℃', 'C', 'degc', 'celsius'}, u = 'degC';
                case {'m3'}, u = 'm^3';
                case {'kg/m3'}, u = 'kg/m^3';
                case {'g/cm3'}, u = 'g/cm^3';
                case {'sec', 'secs', 'second', 'seconds'}, u = 's';
                case {'mins', 'minute', 'minutes'}, u = 'min';
                case {'hr', 'hrs', 'hour', 'hours'}, u = 'h';
                case {'day', 'days'}, u = 'd';
            end
        end

        function ty = infer_type(u)
            % 按 ESML v3.0.1 内核原生量纲表（全部 57 个标准单位）自动推导物理类型
            u = Lura.normalize_unit(u);
            switch u
                case {'s', 'ms', 'us', 'min', 'h', 'd'}
                    ty = 'Time';
                case {'K', 'degC'}
                    ty = 'Temperature';
                case {'deltaK'}
                    ty = 'TemperatureDifference';
                case {'Pa', 'kPa', 'MPa', 'bar', 'Pag', 'kPag', 'MPag', 'barg'}
                    ty = 'Pressure';
                case {'W', 'kW', 'MW', 'GW', 'J/s', 'kJ/s'}
                    ty = 'Power';
                case {'J', 'kJ', 'MJ', 'GJ', 'Wh', 'kWh', 'MWh'}
                    ty = 'Energy';
                case {'J/kg', 'kJ/kg', 'MJ/kg'}
                    ty = 'SpecificEnthalpy';
                case {'kg', 'g'}
                    ty = 'Mass';
                case {'kg/s', 'kg/min', 'kg/h', 'g/s'}
                    ty = 'MassFlow';
                case {'m', 'mm', 'cm', 'km'}
                    ty = 'Length';
                case {'m^3', 'L'}
                    ty = 'Volume';
                case {'kg/m^3', 'g/cm^3'}
                    ty = 'Density';
                case {'m/s', 'km/h'}
                    ty = 'Velocity';
                case {'V', 'kV'}
                    ty = 'Voltage';
                case {'A', 'kA'}
                    ty = 'Current';
                case {'rad'}
                    ty = 'Angle';
                case {'mol'}
                    ty = 'Moles';
                case {'mol/s'}
                    ty = 'MolarFlow';
                case {'kg/mol'}
                    ty = 'MolarMass';
                otherwise
                    ty = 'Real';
            end
        end

        function s = fmt_unit(u)
            % 格式化单位方括号后缀（无单位时返回空字符串）
            u = Lura.normalize_unit(u);
            if isempty(u), s = ''; else, s = [' [' u ']']; end
        end

        function id = sanitize_ident(raw, fallback)
            % 将任意字符串清洗为合法 ESML 标识符（折叠连续下划线防止触发 ESML-P005）
            if nargin < 2, fallback = 'LuraModel'; end
            s = regexprep(strtrim(char(raw)), '[^A-Za-z0-9_]', '_');
            s = regexprep(s, '_+', '_');
            if isempty(s) || strcmp(s, '_')
                id = char(fallback);
                return;
            end
            if ~isempty(regexp(s, '^[0-9]', 'once'))
                s = ['m_' s];
            end
            id = s;
        end

        function clean = strip_obs_key(rawKey)
            % 剥离观测键中的单位方括号后缀（如 [MPa]）与默认实例前缀（m.）
            s = strtrim(char(rawKey));
            s = regexprep(s, '\s*\[[^\]]*\]\s*$', '');
            s = regexprep(s, '^m\.', '');
            clean = strtrim(s);
        end
    end

    methods (Static, Access = private)
        function nm = validate_symbol_name(rawName, roleLabel)
            % 校验模型参数/变量标识符格式（非空、合法 ESML 标识符且不含保留双下划线 __）
            nm = strtrim(char(rawName));
            if isempty(nm) || isempty(regexp(nm, '^[A-Za-z_][A-Za-z0-9_]*$', 'once'))
                error('Lura:InvalidIdentifier', '%s名称 "%s" 不是合法的 ESML 标识符（需以字母或下划线开头，仅含字母/数字/下划线）。', roleLabel, nm);
            end
            if Lura.str_contains(nm, '__')
                error('Lura:InvalidIdentifier', '%s名称 "%s" 包含 ESML 保留双下划线 "__"（ESML-P005）。', roleLabel, nm);
            end
        end

        function tu = validate_time_unit(rawUnit)
            % 校验并规范化动态仿真时间单位
            tu = Lura.normalize_unit(rawUnit);
            if isempty(tu), tu = 's'; end
            if ~any(strcmp(tu, {'s', 'ms', 'us', 'min', 'h', 'd'}))
                error('Lura:InvalidTimeUnit', '不支持的时间单位 "%s"，仅支持 s / ms / us / min / h / d。', tu);
            end
        end

        function id = bound_ident(prefix, varName)
            % 构造边界约束与边界参数的合法标识符，防止前导下划线拼出双下划线 ESML-P005
            tail = regexprep(char(varName), '^_+', '');
            if isempty(tail), tail = 'v'; end
            id = regexprep([char(prefix) '_' tail], '_+', '_');
        end

        function [ok, matchVarToEq, visited] = kuhn_augment(ei, adj, matchVarToEq, visited)
            % Kuhn 二部图增广路递归辅助（用于缩减空间优化等式-状态变量最大匹配）
            ok = false;
            cands = adj{ei};
            for ci = 1:numel(cands)
                vi = cands(ci);
                if visited(vi)
                    continue;
                end
                visited(vi) = true;
                if matchVarToEq(vi) == 0
                    matchVarToEq(vi) = ei;
                    ok = true;
                    return;
                else
                    [subOk, nextMatch, visited] = Lura.kuhn_augment(matchVarToEq(vi), adj, matchVarToEq, visited);
                    if subOk
                        nextMatch(vi) = ei;
                        matchVarToEq = nextMatch;
                        ok = true;
                        return;
                    end
                end
            end
        end

        function sha = default_platform_sha256()
            % 官方 v3.0.1 社区运行库发布物 SHA-256（与 v3.0.1-runtime 的 SHA256SUMS.txt 一致）
            if ispc
                sha = '46f88bb30874206f358261668152b86a2c918cd0042a65b2c3532141acbb6741';
            elseif isunix && ~Lura.is_mac()
                sha = 'c6cf3c04db3ba6052f267d02596720ff2e9ebe8c8e46f0c5a9a72b4b3d4f7e33';
            else
                sha = '';
            end
        end

        function tf = is_mac()
            % 便携 macOS 平台检测（兼容未内置 ismac 函数的 MWORKS.Syslab 2026a TyMLang）
            tf = (exist('ismac', 'builtin') > 0 || exist('ismac', 'file') > 0) && ismac;
        end

        function tf = is_octave()
            % 判断当前运行宿主是否为 GNU Octave
            tf = exist('OCTAVE_VERSION', 'builtin') > 0;
        end

        function tf = has_matlab_ffi()
            % 判断当前宿主是否具备 MATLAB 原生 loadlibrary / calllib 能力
            tf = ~Lura.is_octave() && (exist('loadlibrary') > 0) && (exist('calllib') > 0);
        end

        function tf = has_syslab_bridge()
            % 判断当前宿主是否具备 MWORKS.Syslab jeval/jcall 与 bridges/EsmlBridge.jl
            rootDir = fileparts(mfilename('fullpath'));
            jlPath = fullfile(rootDir, 'bridges', 'EsmlBridge.jl');
            tf = (exist('jeval') > 0) && (exist('jcall') > 0) && isfile(jlPath);
        end

        function raw = abi_call_matlab(op, varargin)
            % MATLAB 原生 loadlibrary / calllib 后端（完整覆盖 9 项 C-ABI 导出符号）
            Lura.ensure_lib();
            switch lower(strtrim(char(op)))
                case 'abi'
                    raw = sprintf('%u', uint32(calllib('libesml_public', 'esml_public_abi_version')));
                case 'version'
                    ptr = calllib('libesml_public', 'esml_public_version');
                    raw = Lura.take_c_string(ptr);
                case 'fluids'
                    ptr = calllib('libesml_public', 'esml_public_allowed_fluids');
                    raw = Lura.take_c_string(ptr);
                case 'check'
                    [sb, slen] = Lura.utf8_bytes(varargin{1});
                    ptr = calllib('libesml_public', 'esml_public_check', sb, slen);
                    raw = Lura.take_c_string(ptr);
                case 'fmt'
                    [sb, slen] = Lura.utf8_bytes(varargin{1});
                    toXml = false;
                    if numel(varargin) >= 2, toXml = logical(varargin{2}); end
                    ptr = calllib('libesml_public', 'esml_public_fmt', sb, slen, int32(toXml));
                    raw = Lura.take_c_string(ptr);
                case 'run'
                    [sb, slen] = Lura.utf8_bytes(varargin{1});
                    taskName = '';
                    if numel(varargin) >= 2, taskName = char(varargin{2}); end
                    [tb, tlen] = Lura.utf8_bytes(taskName);
                    ptr = calllib('libesml_public', 'esml_public_run', sb, slen, tb, tlen);
                    raw = Lura.take_c_string(ptr);
                case 'props_tp'
                    [pb, plen] = Lura.utf8_bytes(varargin{1});
                    [fb, flen] = Lura.utf8_bytes(varargin{2});
                    ptr = calllib('libesml_public', 'esml_public_props_tp', pb, plen, fb, flen, double(varargin{3}), double(varargin{4}));
                    raw = Lura.take_c_string(ptr);
                case 'props_tx'
                    [pb, plen] = Lura.utf8_bytes(varargin{1});
                    [fb, flen] = Lura.utf8_bytes(varargin{2});
                    ptr = calllib('libesml_public', 'esml_public_props_tx', pb, plen, fb, flen, double(varargin{3}), double(varargin{4}));
                    raw = Lura.take_c_string(ptr);
                otherwise
                    error('Lura:InvalidAbiOp', '不支持的 ESML C-ABI 操作：%s', char(op));
            end
        end

        function ensure_syslab_bridge(libPath)
            % 在 MWORKS.Syslab 中按需加载 bridges/EsmlBridge.jl；传入非空 libPath 时同时绑定社区运行库
            rootDir = fileparts(mfilename('fullpath'));
            jlPath = fullfile(rootDir, 'bridges', 'EsmlBridge.jl');
            if ~isfile(jlPath)
                error('Lura:BridgeNotFound', '未找到 MWORKS.Syslab Julia 桥接文件：%s', jlPath);
            end
            escaped = strrep(strrep(strrep(jlPath, '\', '\\'), '"', '\"'), '$', '\$');
            jeval(sprintf('if !isdefined(Main, :EsmlBridge); include("%s"); end', escaped));
            if nargin >= 1 && ~isempty(strtrim(char(libPath)))
                jcall('-return', 'uint8', 'EsmlBridge.ensurelib_bytes', ...
                    Julia(Lura.utf8_raw_bytes(libPath), 'Vector{UInt8}'));
            end
        end

        function txt = decode_syslab_bytes(jv)
            % 将 TyMLang jcall('-return','uint8',...) 返回的字节对象无损解码为 UTF-8 字符向量
            if isa(jv, 'uint8')
                rawBytes = jv;
            else
                rawBytes = uint8(fromJulia(jv, 'uint8'));
            end
            txt = Lura.utf8_decode(rawBytes);
        end

        function raw = abi_call_syslab(op, varargin)
            % MWORKS.Syslab (TyMLang) jeval / jcall + bridges/EsmlBridge.jl 后端
            libPath = Lura.resolve_lib_path();
            if ~isfile(libPath)
                error('Lura:LibNotFound', ...
                    '未找到本地 ESML 社区运行库：%s（请先执行 Lura.install_runtime() 一键下载，或设置环境变量 ESML_PUBLIC_LIB）', libPath);
            end
            Lura.ensure_syslab_bridge(libPath);
            switch lower(strtrim(char(op)))
                case 'abi'
                    jv = jcall('-return', 'uint8', 'EsmlBridge.abi_bytes');
                case 'version'
                    jv = jcall('-return', 'uint8', 'EsmlBridge.version_bytes');
                case 'fluids'
                    jv = jcall('-return', 'uint8', 'EsmlBridge.fluids_bytes');
                case 'check'
                    jv = jcall('-return', 'uint8', 'EsmlBridge.check_bytes', ...
                        Julia(Lura.utf8_raw_bytes(varargin{1}), 'Vector{UInt8}'));
                case 'fmt'
                    toXml = false;
                    if numel(varargin) >= 2, toXml = logical(varargin{2}); end
                    jv = jcall('-return', 'uint8', 'EsmlBridge.fmt_bytes', ...
                        Julia(Lura.utf8_raw_bytes(varargin{1}), 'Vector{UInt8}'), ...
                        Julia(logical(toXml), 'Bool'));
                case 'run'
                    taskName = '';
                    if numel(varargin) >= 2, taskName = char(varargin{2}); end
                    if isempty(taskName)
                        jv = jcall('-return', 'uint8', 'EsmlBridge.run_bytes', ...
                            Julia(Lura.utf8_raw_bytes(varargin{1}), 'Vector{UInt8}'));
                    else
                        jv = jcall('-return', 'uint8', 'EsmlBridge.run_bytes', ...
                            Julia(Lura.utf8_raw_bytes(varargin{1}), 'Vector{UInt8}'), ...
                            Julia(Lura.utf8_raw_bytes(taskName), 'Vector{UInt8}'));
                    end
                case 'props_tp'
                    T = double(varargin{3});
                    p = double(varargin{4});
                    jv = jcall('-return', 'uint8', 'EsmlBridge.props_tp_bytes', ...
                        Julia(Lura.utf8_raw_bytes(varargin{1}), 'Vector{UInt8}'), ...
                        Julia(Lura.utf8_raw_bytes(varargin{2}), 'Vector{UInt8}'), ...
                        Julia(double(T), 'Float64'), ...
                        Julia(double(p), 'Float64'));
                case 'props_tx'
                    T = double(varargin{3});
                    x = double(varargin{4});
                    jv = jcall('-return', 'uint8', 'EsmlBridge.props_tx_bytes', ...
                        Julia(Lura.utf8_raw_bytes(varargin{1}), 'Vector{UInt8}'), ...
                        Julia(Lura.utf8_raw_bytes(varargin{2}), 'Vector{UInt8}'), ...
                        Julia(double(T), 'Float64'), ...
                        Julia(double(x), 'Float64'));
                otherwise
                    error('Lura:InvalidAbiOp', '不支持的 ESML C-ABI 操作：%s', char(op));
            end
            raw = Lura.decode_syslab_bytes(jv);
        end

        function pyCmd = resolve_python_executable()
            % 解析本机 Python 3 可执行命令（优先 ESML_PYTHON，随后按平台探测 python3 / python / py -3）
            envPy = strtrim(getenv('ESML_PYTHON'));
            if ~isempty(envPy)
                pyCmd = Lura.shell_quote(envPy);
                return;
            end
            if ispc
                cands = {'python', 'python3', 'py -3'};
            else
                cands = {'python3', 'python'};
            end
            for i = 1:numel(cands)
                [st, ~] = system([cands{i} ' -c "import sys; raise SystemExit(0 if sys.version_info[0]>=3 else 1)"']);
                if st == 0
                    pyCmd = cands{i};
                    return;
                end
            end
            error('Lura:PythonNotFound', ...
                'ESML_BACKEND=python 需要本机可用的 Python 3（仅依赖标准库，无第三方包要求），请安装 Python 3 或设置环境变量 ESML_PYTHON。');
        end

        function raw = abi_call_python(op, varargin)
            % GNU Octave / 兜底 Python 桥后端（system + bridges/esml_bridge.py，请求与响应经临时 UTF-8 JSON 文件传输）
            rootDir = fileparts(mfilename('fullpath'));
            bridgePy = fullfile(rootDir, 'bridges', 'esml_bridge.py');
            if ~isfile(bridgePy)
                error('Lura:BridgeNotFound', '未找到 Python C-ABI 桥接脚本：%s', bridgePy);
            end
            opKey = lower(strtrim(char(op)));
            needLib = ~strcmp(opKey, 'sha256_file');
            libPath = '';
            if needLib
                libPath = Lura.resolve_lib_path();
                if ~isfile(libPath)
                    error('Lura:LibNotFound', ...
                        '未找到本地 ESML 社区运行库：%s（请先执行 Lura.install_runtime() 一键下载，或设置环境变量 ESML_PUBLIC_LIB）', libPath);
                end
            end

            switch opKey
                case {'abi', 'version', 'fluids'}
                    req = struct('op', opKey);
                case 'sha256_file'
                    req = struct('op', 'sha256_file', 'path', char(varargin{1}));
                case 'check'
                    req = struct('op', 'check', ...
                        'src', Lura.base64_encode_bytes(Lura.utf8_raw_bytes(varargin{1})));
                case 'fmt'
                    toXml = false;
                    if numel(varargin) >= 2, toXml = logical(varargin{2}); end
                    req = struct('op', 'fmt', ...
                        'src', Lura.base64_encode_bytes(Lura.utf8_raw_bytes(varargin{1})), ...
                        'to_xml', toXml);
                case 'run'
                    taskName = '';
                    if numel(varargin) >= 2, taskName = char(varargin{2}); end
                    req = struct('op', 'run', ...
                        'src', Lura.base64_encode_bytes(Lura.utf8_raw_bytes(varargin{1})), ...
                        'task', Lura.base64_encode_bytes(Lura.utf8_raw_bytes(taskName)));
                case 'props_tp'
                    req = struct('op', 'props_tp', ...
                        'prop', char(varargin{1}), 'fluid', char(varargin{2}), ...
                        'T', double(varargin{3}), 'p', double(varargin{4}));
                case 'props_tx'
                    req = struct('op', 'props_tx', ...
                        'prop', char(varargin{1}), 'fluid', char(varargin{2}), ...
                        'T', double(varargin{3}), 'x', double(varargin{4}));
                otherwise
                    error('Lura:InvalidAbiOp', '不支持的 ESML C-ABI 操作：%s', char(op));
            end

            reqFile = [tempname '.req.json'];
            respFile = [tempname '.resp.json'];
            cReq = onCleanup(@() Lura.safe_delete(reqFile)); %#ok<NASGU>
            cResp = onCleanup(@() Lura.safe_delete(respFile)); %#ok<NASGU>
            Lura.write_utf8_file(reqFile, Lura.to_json(req));

            pyCmd = Lura.resolve_python_executable();
            if needLib && ~isempty(libPath)
                cmd = sprintf('%s %s --lib %s --request-file %s --response-file %s', ...
                    pyCmd, Lura.shell_quote(bridgePy), Lura.shell_quote(libPath), ...
                    Lura.shell_quote(reqFile), Lura.shell_quote(respFile));
            else
                cmd = sprintf('%s %s --request-file %s --response-file %s', ...
                    pyCmd, Lura.shell_quote(bridgePy), ...
                    Lura.shell_quote(reqFile), Lura.shell_quote(respFile));
            end
            [st, cmdOut] = system(cmd);
            if ~isfile(respFile)
                error('Lura:BridgeError', 'Python 桥执行 %s 失败（退出码 %d）：%s', opKey, st, strtrim(cmdOut));
            end
            respTxt = Lura.read_utf8_file(respFile);
            env = jsondecode(respTxt);
            if ~isstruct(env) || ~isfield(env, 'ok') || ~env.ok
                errMsg = strtrim(cmdOut);
                if isstruct(env) && isfield(env, 'error')
                    errMsg = char(env.error);
                end
                if Lura.str_contains(errMsg, 'FileNotFoundError')
                    error('Lura:LibNotFound', '%s', errMsg);
                end
                error('Lura:BridgeError', 'Python 桥执行 %s 返回失败：%s', opKey, errMsg);
            end
            if isnumeric(env.value)
                raw = sprintf('%u', uint32(env.value));
            else
                raw = char(env.value);
            end
        end

        function homeDir = user_home_dir()
            % 无 Java 依赖地解析当前用户主目录：优先 USERPROFILE / HOME，缺失时回退空串供上层落盘 tempdir()
            if ispc
                cands = {strtrim(getenv('USERPROFILE')), strtrim(getenv('HOME'))};
                hd = strtrim(getenv('HOMEDRIVE'));
                hp = strtrim(getenv('HOMEPATH'));
                if ~isempty(hd) && ~isempty(hp)
                    cands{end+1} = [hd hp];
                end
            else
                cands = {strtrim(getenv('HOME')), strtrim(getenv('USERPROFILE'))};
            end
            for i = 1:numel(cands)
                if ~isempty(cands{i})
                    homeDir = cands{i};
                    return;
                end
            end
            homeDir = '';
        end

        function tf = is_hex_sha256(s)
            % 校验字符串是否为合法 64 位小写十六进制 SHA-256 摘要
            c = char(s);
            tf = (numel(c) == 64) && ~isempty(regexp(c, '^[0-9a-f]{64}$', 'once'));
        end

        function tf = str_contains(str, pat)
            % 便携子串包含判断（兼容无 contains 函数的 GNU Octave）
            s = char(str);
            p = char(pat);
            if isempty(p)
                tf = true;
            else
                tf = ~isempty(strfind(s, p)); %#ok<STREMP>
            end
        end

        function lines = str_splitlines(str)
            % 便携按行拆分（兼容无 splitlines 函数的 GNU Octave）
            lines = regexp(char(str), '\r?\n', 'split');
        end

        function txt = to_json(val)
            % 便携 JSON 编码：优先调用原生 jsonencode，缺失时（如 MWORKS.Syslab 2026a）回退纯 M 递归编码器
            if exist('jsonencode', 'builtin') > 0 || exist('jsonencode', 'file') > 0
                txt = char(jsonencode(val));
                return;
            end
            txt = Lura.json_encode_value(val);
        end

        function txt = json_encode_value(val)
            % 纯 M 递归 JSON 编码器（支持 struct / cell / char / string / logical / numeric / 空数组 + 字符串转义）
            if ischar(val)
                if isempty(val)
                    txt = '""';
                elseif size(val, 1) > 1
                    rows = cell(1, size(val, 1));
                    for r = 1:size(val, 1)
                        rows{r} = ['"' Lura.json_escape_str(val(r, :)) '"'];
                    end
                    txt = ['[' strjoin(rows, ',') ']'];
                else
                    txt = ['"' Lura.json_escape_str(val) '"'];
                end
                return;
            end

            if isstring(val)
                if isempty(val)
                    txt = '[]';
                elseif isscalar(val)
                    if (exist('ismissing', 'builtin') > 0 || exist('ismissing', 'file') > 0) && ismissing(val)
                        txt = 'null';
                    else
                        txt = ['"' Lura.json_escape_str(char(val)) '"'];
                    end
                elseif isvector(val)
                    parts = cell(1, numel(val));
                    for i = 1:numel(val)
                        parts{i} = Lura.json_encode_value(val(i));
                    end
                    txt = ['[' strjoin(parts, ',') ']'];
                else
                    rows = cell(1, size(val, 1));
                    for r = 1:size(val, 1)
                        rows{r} = Lura.json_encode_value(val(r, :));
                    end
                    txt = ['[' strjoin(rows, ',') ']'];
                end
                return;
            end

            if islogical(val)
                if isempty(val)
                    txt = '[]';
                elseif isscalar(val)
                    if val
                        txt = 'true';
                    else
                        txt = 'false';
                    end
                elseif isvector(val)
                    parts = cell(1, numel(val));
                    for i = 1:numel(val)
                        if val(i)
                            parts{i} = 'true';
                        else
                            parts{i} = 'false';
                        end
                    end
                    txt = ['[' strjoin(parts, ',') ']'];
                else
                    rows = cell(1, size(val, 1));
                    for r = 1:size(val, 1)
                        rows{r} = Lura.json_encode_value(val(r, :));
                    end
                    txt = ['[' strjoin(rows, ',') ']'];
                end
                return;
            end

            if isnumeric(val)
                if isempty(val)
                    txt = '[]';
                elseif isscalar(val)
                    d = double(val);
                    if ~isreal(d)
                        d = real(d);
                    end
                    if ~isfinite(d)
                        txt = 'null';
                    elseif d == 0
                        txt = '0';
                    else
                        txt = sprintf('%.17g', d);
                    end
                elseif isvector(val)
                    parts = cell(1, numel(val));
                    for i = 1:numel(val)
                        parts{i} = Lura.json_encode_value(val(i));
                    end
                    txt = ['[' strjoin(parts, ',') ']'];
                elseif ndims(val) == 2
                    rows = cell(1, size(val, 1));
                    for r = 1:size(val, 1)
                        rows{r} = Lura.json_encode_value(val(r, :));
                    end
                    txt = ['[' strjoin(rows, ',') ']'];
                else
                    flat = val(:);
                    parts = cell(1, numel(flat));
                    for i = 1:numel(flat)
                        parts{i} = Lura.json_encode_value(flat(i));
                    end
                    txt = ['[' strjoin(parts, ',') ']'];
                end
                return;
            end

            if iscell(val)
                if isempty(val)
                    txt = '[]';
                elseif isvector(val)
                    parts = cell(1, numel(val));
                    for i = 1:numel(val)
                        parts{i} = Lura.json_encode_value(val{i});
                    end
                    txt = ['[' strjoin(parts, ',') ']'];
                elseif ndims(val) == 2
                    rows = cell(1, size(val, 1));
                    for r = 1:size(val, 1)
                        rowParts = cell(1, size(val, 2));
                        for c = 1:size(val, 2)
                            rowParts{c} = Lura.json_encode_value(val{r, c});
                        end
                        rows{r} = ['[' strjoin(rowParts, ',') ']'];
                    end
                    txt = ['[' strjoin(rows, ',') ']'];
                else
                    flat = val(:);
                    parts = cell(1, numel(flat));
                    for i = 1:numel(flat)
                        parts{i} = Lura.json_encode_value(flat{i});
                    end
                    txt = ['[' strjoin(parts, ',') ']'];
                end
                return;
            end

            if isstruct(val)
                if isempty(val)
                    txt = '[]';
                elseif isscalar(val)
                    fns = fieldnames(val);
                    if isempty(fns)
                        txt = '{}';
                        return;
                    end
                    parts = cell(1, numel(fns));
                    for i = 1:numel(fns)
                        k = fns{i};
                        parts{i} = ['"' Lura.json_escape_str(k) '":' Lura.json_encode_value(val.(k))];
                    end
                    txt = ['{' strjoin(parts, ',') '}'];
                else
                    parts = cell(1, numel(val));
                    for i = 1:numel(val)
                        parts{i} = Lura.json_encode_value(val(i));
                    end
                    txt = ['[' strjoin(parts, ',') ']'];
                end
                return;
            end

            try
                txt = ['"' Lura.json_escape_str(char(val)) '"'];
            catch
                txt = 'null';
            end
        end

        function out = json_escape_str(s)
            % 按 RFC 8259 转义 JSON 字符串特殊字符与 ASCII 控制字符（无损保留合法 UTF-8 中文）
            c = char(s);
            if isempty(c)
                out = '';
                return;
            end
            c = strrep(c, '\', '\\');
            c = strrep(c, '"', '\"');
            c = strrep(c, char(8), '\b');
            c = strrep(c, char(12), '\f');
            c = strrep(c, char(10), '\n');
            c = strrep(c, char(13), '\r');
            c = strrep(c, char(9), '\t');
            codes = double(c);
            if any(codes < 32)
                parts = cell(1, numel(c));
                for i = 1:numel(c)
                    if codes(i) < 32
                        parts{i} = sprintf('\\u%04x', codes(i));
                    else
                        parts{i} = c(i);
                    end
                end
                out = [parts{:}];
            else
                out = c;
            end
        end

        function txt = read_url_text(url, timeoutSec)
            % 便携 HTTP 文本读取：优先原生 webread，缺失时回退 download_file（支持 Syslab Julia 桥与 curl）
            if nargin < 2 || isempty(timeoutSec), timeoutSec = 20; end
            tSec = max(1, round(double(timeoutSec)));
            if (exist('webread', 'file') > 0 || exist('webread', 'builtin') > 0) && ...
                    (exist('weboptions', 'file') > 0 || exist('weboptions', 'builtin') > 0)
                txt = char(webread(url, weboptions('Timeout', tSec)));
                return;
            end
            tmpFile = [tempname '.url.txt'];
            cTmp = onCleanup(@() Lura.safe_delete(tmpFile)); %#ok<NASGU>
            Lura.download_file(tmpFile, url, tSec);
            txt = Lura.read_utf8_file(tmpFile);
        end

        function assert_web_http_available()
            % 前置检测远端 REST 所需的 webread / webwrite / weboptions（如 MWORKS.Syslab 2026a 尚未内置）
            hasRead = (exist('webread', 'builtin') > 0) || (exist('webread', 'file') > 0);
            hasWrite = (exist('webwrite', 'builtin') > 0) || (exist('webwrite', 'file') > 0);
            hasOpts = (exist('weboptions', 'builtin') > 0) || (exist('weboptions', 'file') > 0);
            if ~(hasRead && hasWrite && hasOpts)
                error('Lura:RemoteHttpUnavailable', ...
                    ['[LURA-LIB-005] 当前 M 语言运行时未内置 webread / webwrite / weboptions（例如 MWORKS.Syslab 2026a 尚未内置 HTTP REST 函数），' ...
                     '无法执行远端求解模式（remote=true）。' ...
                     '当前环境支持完整本地求解模式（remote=false，含 Lura.install_runtime / Lura.library_fetch / Lura.props / solve）；' ...
                     '如需使用远端模式，请升级至 MWORKS.Syslab 2026b+ 或使用 MATLAB / GNU Octave 11+。']);
            end
        end

        function download_file(destPath, url, timeoutSec)
            % 便携 HTTP 文件下载：websave（MATLAB）-> urlwrite（GNU Octave）-> EsmlBridge.download_file_bytes（MWORKS.Syslab）-> curl -L -o
            if nargin < 3 || isempty(timeoutSec), timeoutSec = 120; end
            tSec = max(1, round(double(timeoutSec)));
            if exist('websave', 'file') > 0 || exist('websave', 'builtin') > 0
                if exist('weboptions', 'file') > 0 || exist('weboptions', 'builtin') > 0
                    websave(destPath, url, weboptions('Timeout', tSec));
                else
                    websave(destPath, url);
                end
                return;
            end
            if exist('urlwrite', 'file') > 0 || exist('urlwrite', 'builtin') > 0
                try
                    urlwrite(url, destPath);
                    if isfile(destPath)
                        return;
                    end
                catch
                    % 回退后续下载通道
                end
            end
            if Lura.has_syslab_bridge()
                try
                    Lura.ensure_syslab_bridge('');
                    jcall('-return', 'uint8', 'EsmlBridge.download_file_bytes', ...
                        Julia(Lura.utf8_raw_bytes(url), 'Vector{UInt8}'), ...
                        Julia(Lura.utf8_raw_bytes(destPath), 'Vector{UInt8}'));
                    if isfile(destPath)
                        return;
                    end
                catch
                    % 回退 curl 兜底
                end
            end
            cmd = sprintf('curl -fsSL --max-time %d -o %s %s', ...
                tSec, Lura.shell_quote(destPath), Lura.shell_quote(url));
            [st, out] = system(cmd);
            if st ~= 0 || ~isfile(destPath)
                error('Lura:DownloadFailed', '下载 %s 失败（curl 退出码 %d）：%s', url, st, strtrim(out));
            end
        end

        function q = shell_quote(arg)
            % 跨平台命令行参数安全转义
            s = char(arg);
            if ispc
                q = ['"' strrep(s, '"', '\"') '"'];
            else
                sq = char(39);
                q = [sq strrep(s, sq, [sq '\' sq sq]) sq];
            end
        end

        function nm = make_valid_name(rawKey)
            % 便携合法结构体字段名转换（兼容 MATLAB / Syslab / GNU Octave）
            s = char(rawKey);
            try
                nm = matlab.lang.makeValidName(s);
                return;
            catch
            end
            nm = regexprep(s, '[^A-Za-z0-9_]', '_');
            nm = regexprep(nm, '_+', '_');
            if isempty(nm)
                nm = 'x';
            elseif ~isempty(regexp(nm, '^[0-9]', 'once'))
                nm = ['x' nm];
            end
        end

        function b64 = base64_encode_bytes(rawBytes)
            % 便携 Base64 编码：依次尝试 matlab.net.base64encode -> Octave base64_encode -> 纯 M RFC 4648 实现
            u = uint8(rawBytes(:));
            if isempty(u)
                b64 = '';
                return;
            end
            try
                b64 = char(matlab.net.base64encode(u));
                return;
            catch
            end
            if exist('base64_encode', 'builtin') > 0 || exist('base64_encode', 'file') > 0
                try
                    b64 = regexprep(char(base64_encode(u)), '\s+', '');
                    return;
                catch
                end
            end
            alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
            n = numel(u);
            pad = mod(3 - mod(n, 3), 3);
            if pad > 0
                u = [u; zeros(pad, 1, 'uint8')];
            end
            g = reshape(uint32(u), 3, []);
            v = bitshift(g(1, :), 16) + bitshift(g(2, :), 8) + g(3, :);
            idx = [ ...
                bitand(bitshift(v, -18), uint32(63)); ...
                bitand(bitshift(v, -12), uint32(63)); ...
                bitand(bitshift(v, -6),  uint32(63)); ...
                bitand(v,                uint32(63))];
            b64 = alphabet(double(idx(:).') + 1);
            if pad > 0
                b64(end - pad + 1 : end) = '=';
            end
        end

        function raw = utf8_raw_bytes(str)
            % 将字符串转为 UTF-8 uint8 行向量（允许空向量）
            s = char(str);
            if isempty(s)
                raw = uint8([]);
                return;
            end
            if exist('unicode2native', 'builtin') > 0 || exist('unicode2native', 'file') > 0
                raw = uint8(unicode2native(s, 'UTF-8'));
            else
                raw = uint8(s);
            end
            raw = reshape(raw, 1, []);
        end

        function txt = utf8_decode(rawBytes)
            % 将 UTF-8 uint8 字节向量解码为 char 字符向量
            u = uint8(rawBytes(:).');
            if isempty(u)
                txt = '';
                return;
            end
            if exist('native2unicode', 'builtin') > 0 || exist('native2unicode', 'file') > 0
                txt = char(native2unicode(u, 'UTF-8'));
            else
                txt = char(u);
            end
        end

        function txt = read_utf8_file(filePath)
            % 以二进制 UTF-8 方式读取文本文件，避免 Windows 默认代码页乱码
            fid = fopen(filePath, 'rb');
            if fid < 0
                error('Lura:FileReadError', '无法读取文件：%s', filePath);
            end
            c = onCleanup(@() fclose(fid)); %#ok<NASGU>
            raw = fread(fid, Inf, '*uint8');
            txt = Lura.utf8_decode(raw);
        end

        function write_utf8_file(filePath, txt)
            % 以二进制 UTF-8 方式写入文本文件
            fid = fopen(filePath, 'wb');
            if fid < 0
                error('Lura:FileWriteError', '无法写入文件：%s', filePath);
            end
            c = onCleanup(@() fclose(fid)); %#ok<NASGU>
            raw = Lura.utf8_raw_bytes(txt);
            if ~isempty(raw)
                fwrite(fid, raw, 'uint8');
            end
        end

        function safe_delete(filePath)
            % 安全删除临时文件（忽略不存在或删除失败异常）
            if ~isempty(filePath) && isfile(filePath)
                try
                    delete(filePath);
                catch
                end
            end
        end

        function [bytesArg, byteLen] = utf8_bytes(str)
            % 将字符串转为 UTF-8 uint8 缓冲与长度（空串返回占位单字节与长度 0，避免空指针未定义行为）
            raw = Lura.utf8_raw_bytes(str);
            if isempty(raw)
                bytesArg = uint8(0);
                byteLen = uint64(0);
            else
                bytesArg = raw;
                byteLen = uint64(numel(raw));
            end
        end

        function txt = take_c_string(ptr)
            % 安全读取 C-ABI 返回字符串：仅对真实 lib.pointer 调用 esml_public_free_string，
            % 避免将 MATLAB loadlibrary 自动拷贝得到的 char 向量传回 Rust 释放函数。
            if isa(ptr, 'lib.pointer')
                if isNull(ptr)
                    txt = '';
                    return;
                end
                txt = char(ptr.Value);
                calllib('libesml_public', 'esml_public_free_string', ptr);
            else
                txt = char(ptr);
            end
        end

        function fl = normalize_fluid_name(fluidName)
            % 规范化 6 种内置参考工质及其常见工程别名
            key = lower(strtrim(char(fluidName)));
            switch key
                case {'water', 'h2o', 'steam', 'r718'}, fl = 'water';
                case {'air', 'r729'}, fl = 'air';
                case {'co2', 'carbondioxide', 'r744'}, fl = 'co2';
                case {'r134a'}, fl = 'r134a';
                case {'nh3', 'ammonia', 'r717'}, fl = 'nh3';
                case {'ch4', 'methane', 'r50'}, fl = 'ch4';
                otherwise
                    error('Lura:PropsDomainError', ...
                        '不支持的工质 "%s"（内置 6 种参考工质：water, air, co2, r134a, nh3, ch4；亦支持 h2o/steam/ammonia/methane 别名）。', ...
                        char(fluidName));
            end
        end

        function pr = normalize_prop_name(propName)
            % 规范化热物性名称及其常用别名（与 Lura.jl / pylura 一致）
            key = lower(strtrim(char(propName)));
            switch key
                case {'h', 'enthalpy'}, pr = 'h';
                case {'s', 'entropy'}, pr = 's';
                case {'rho', 'd', 'density'}, pr = 'rho';
                case {'cp'}, pr = 'cp';
                case {'cv'}, pr = 'cv';
                case {'u'}, pr = 'u';
                case {'mu', 'viscosity', 'dynamic_viscosity'}, pr = 'mu';
                case {'k', 'lambda', 'conductivity', 'thermal_conductivity'}, pr = 'k';
                case {'a'}, pr = 'a';
                case {'psat'}, pr = 'psat';
                case {'tsat'}, pr = 'tsat';
                otherwise
                    error('Lura:PropsDomainError', ...
                        '不支持的热物性名称 "%s"（支持 h / s / rho / cp / cv / u / mu / k / a / psat / tsat 及全称别名）。', ...
                        char(propName));
            end
        end

        function dom = fluid_domain(fl)
            % 返回 6 种内置参考工质的物理域护栏参数（T_triple, T_crit, T_max [K], p_max [Pa]）
            switch fl
                case 'water'
                    dom = struct('T_triple', 273.16,  'T_crit', 647.096,  'T_max', 2273.15, 'p_max', 100e6);
                case 'air'
                    dom = struct('T_triple', 59.75,   'T_crit', 132.531,  'T_max', 2000.0,  'p_max', 100e6);
                case 'co2'
                    dom = struct('T_triple', 216.592, 'T_crit', 304.1282, 'T_max', 1100.0,  'p_max', 100e6);
                case 'r134a'
                    dom = struct('T_triple', 169.85,  'T_crit', 374.21,   'T_max', 600.0,   'p_max', 70e6);
                case 'nh3'
                    dom = struct('T_triple', 195.495, 'T_crit', 405.56,   'T_max', 700.0,   'p_max', 100e6);
                case 'ch4'
                    dom = struct('T_triple', 90.694,  'T_crit', 190.564,  'T_max', 700.0,   'p_max', 100e6);
                otherwise
                    error('Lura:PropsDomainError', '未定义工质 %s 的物理域护栏。', fl);
            end
        end

        function fls = extract_fluids_from_source(src)
            % 从 ESML 源码中的 props.tp_<fluid>_* / props.tx_<fluid>_* 提取工质清单
            toks = regexp(char(src), '\bprops\.(?:tp|tx)_([a-z0-9]+)_[a-z0-9_]+\b', 'tokens');
            fls = {};
            for i = 1:numel(toks)
                f = toks{i}{1};
                if ~any(strcmp(fls, f))
                    fls{end+1} = f; %#ok<AGROW>
                end
            end
        end

        function sol = normalize_solution(sol, backendName, rawJson, knownVars)
            % 统一规范化求解返回结构：补齐 backend、清洗键名 values、顶层动态轨迹 time/series（完整保留 observables）
            if ~isstruct(sol)
                return;
            end
            if ~isfield(sol, 'backend') || isempty(sol.backend)
                sol.backend = char(backendName);
            end
            if isfield(sol, 'observables') && isstruct(sol.observables)
                sol.values = Lura.build_clean_field_struct(sol.observables, rawJson, 'observables', knownVars);
            else
                sol.values = struct();
            end
            if isfield(sol, 'details') && isstruct(sol.details) && ...
                    isfield(sol.details, 'trajectory') && isstruct(sol.details.trajectory)
                traj = sol.details.trajectory;
                if isfield(traj, 't') && ~isempty(traj.t)
                    sol.time = reshape(double(traj.t), 1, []);
                else
                    sol.time = [];
                end
                if isfield(traj, 'series') && isstruct(traj.series)
                    sol.series = Lura.build_clean_field_struct(traj.series, rawJson, 'series', knownVars);
                else
                    sol.series = struct();
                end
            else
                sol.time = [];
                sol.series = struct();
            end
        end

        function out = build_clean_field_struct(srcStruct, rawJson, sectionName, knownVars)
            % 从 observables / trajectory.series 构造清洗后的直读结构体（如 m.P_out [MPa] -> P_out）
            out = struct();
            if ~isstruct(srcStruct)
                return;
            end
            fns = fieldnames(srcStruct);
            mappedFns = struct();

            % 1) 优先依据模型显式声明的变量清单做精确映射（覆盖本地与远端 webread 场景）
            if isstruct(knownVars) && ~isempty(knownVars)
                for i = 1:numel(knownVars)
                    vr = knownVars(i);
                    vName = char(vr.name);
                    rawK = ['m.' vName Lura.fmt_unit(vr.unit)];
                    mangledK = Lura.make_valid_name(rawK);
                    if isfield(srcStruct, mangledK)
                        out.(vName) = srcStruct.(mangledK);
                        mappedFns.(mangledK) = true;
                    else
                        exactM = ['m_' vName];
                        prefixM = ['m_' vName '_'];
                        if isfield(srcStruct, exactM)
                            out.(vName) = srcStruct.(exactM);
                            mappedFns.(exactM) = true;
                        else
                            for fi = 1:numel(fns)
                                if startsWith(fns{fi}, prefixM)
                                    out.(vName) = srcStruct.(fns{fi});
                                    mappedFns.(fns{fi}) = true;
                                    break;
                                end
                            end
                        end
                    end
                end
            end

            % 2) 从原始 JSON 键精确剥离 [unit] 与 m. 前缀（覆盖本地 run_esml 与 library_run）
            if ~isempty(rawJson)
                pat = ['"' char(sectionName) '"\s*:\s*\{([^}]*)\}'];
                secTok = regexp(char(rawJson), pat, 'tokens', 'once');
                if ~isempty(secTok)
                    keyToks = regexp(secTok{1}, '"([^"]+)"\s*:', 'tokens');
                    for ki = 1:numel(keyToks)
                        rk = keyToks{ki}{1};
                        mangledK = Lura.make_valid_name(rk);
                        cleanK = Lura.sanitize_ident(Lura.strip_obs_key(rk), 'v');
                        if isfield(srcStruct, mangledK) && ~isfield(out, cleanK)
                            out.(cleanK) = srcStruct.(mangledK);
                            mappedFns.(mangledK) = true;
                        end
                    end
                end
            end

            % 3) 兜底保留尚未映射的剩余字段（对 m_ 前缀自动去前缀，非 m_ 组件字段如 chiller_cap_ft 原样暴露）
            for fi = 1:numel(fns)
                fn = fns{fi};
                if isfield(mappedFns, fn)
                    continue;
                end
                val = srcStruct.(fn);
                if startsWith(fn, 'm_') && numel(fn) > 2
                    ck = regexprep(fn(3:end), '_+$', '');
                    if ~isempty(ck) && ~isfield(out, ck)
                        out.(ck) = val;
                    end
                elseif ~isfield(out, fn)
                    out.(fn) = val;
                end
            end
        end

        function sol = submit_remote_payload(base, payload, apiKey, timeoutSec)
            % 统一 /v1/jobs 远端提交流程：支持同步直返、异步轮询、嵌套 result 解包与全路径 [LURA-LIB-005] 错误封装
            Lura.assert_web_http_available();
            if isempty(apiKey)
                apiKey = strtrim(getenv('ESML_API_KEY'));
            end
            hdrs = {'Content-Type', 'application/json'; 'Accept', 'application/json'};
            if ~isempty(apiKey)
                hdrs(end+1, :) = {'Authorization', ['Bearer ' apiKey]};
                hdrs(end+1, :) = {'X-Ai4E-Key', apiKey};
            end
            opts = weboptions('MediaType', 'application/json', 'HeaderFields', hdrs, 'Timeout', double(timeoutSec));
            try
                sub = webwrite([base '/v1/jobs'], payload, opts);
            catch ME
                error('Lura:RemoteError', '[LURA-LIB-005] 远端提交 POST /v1/jobs 失败：%s', ME.message);
            end

            % 同步直返快速通道
            if isstruct(sub) && isfield(sub, 'ok') && sub.ok && isfield(sub, 'observables')
                sol = Lura.normalize_solution(sub, 'remote', '', struct([]));
                return;
            end

            if isstruct(sub) && isfield(sub, 'job_id')
                jobId = char(sub.job_id);
            elseif isstruct(sub) && isfield(sub, 'id')
                jobId = char(sub.id);
            else
                error('Lura:RemoteError', '[LURA-LIB-005] 远端 POST /v1/jobs 未返回 job_id：%s', Lura.to_json(sub));
            end

            t0 = tic;
            st = sub;
            while true
                try
                    st = webread([base '/v1/jobs/' jobId], opts);
                catch ME
                    error('Lura:RemoteError', '[LURA-LIB-005] 远端轮询任务 %s 状态失败：%s', jobId, ME.message);
                end
                curState = '';
                if isstruct(st) && isfield(st, 'status')
                    curState = lower(char(st.status));
                end
                if any(strcmp(curState, {'succeeded', 'completed', 'done', 'finished', 'ok'}))
                    break;
                end
                if any(strcmp(curState, {'failed', 'error', 'cancelled', 'canceled', 'timed_out'}))
                    error('Lura:RemoteError', '[LURA-LIB-005] 远端 ESML 任务 %s 执行失败（状态=%s）：%s', ...
                        jobId, curState, Lura.to_json(st));
                end
                if toc(t0) > timeoutSec
                    error('Lura:RemoteTimeout', '[LURA-LIB-005] 远端 ESML 任务 %s 超时（>%gs）。', jobId, timeoutSec);
                end
                pause(0.25);
            end

            try
                rawRes = webread([base '/v1/jobs/' jobId '/result'], opts);
            catch ME
                error('Lura:RemoteError', '[LURA-LIB-005] 获取远端任务 %s 结果失败：%s', jobId, ME.message);
            end
            if isstruct(rawRes) && isfield(rawRes, 'result') && isstruct(rawRes.result)
                inner = rawRes.result;
                if (isfield(rawRes, 'ok') && ~rawRes.ok) || (isfield(inner, 'ok') && ~inner.ok)
                    error('Lura:RemoteError', '[LURA-LIB-005] 远端 ESML 任务 %s 返回失败：%s', jobId, Lura.to_json(rawRes));
                end
                sol = inner;
                sol.ok = true;
                sol.job_id = jobId;
                sol.backend = 'remote';
                sol.raw = rawRes;
                sol = Lura.normalize_solution(sol, 'remote', '', struct([]));
                return;
            end
            if ~isstruct(rawRes) || ~isfield(rawRes, 'ok') || ~rawRes.ok
                error('Lura:RemoteError', '[LURA-LIB-005] 远端 ESML 任务 %s 失败：%s', jobId, Lura.to_json(rawRes));
            end
            sol = rawRes;
            sol.job_id = jobId;
            sol.backend = 'remote';
            sol = Lura.normalize_solution(sol, 'remote', '', struct([]));
        end

        function extract_tar_gz(archivePath, outDir)
            % 跨平台解压 .tar.gz（规避 Windows/Octave 下 MSYS tar 拒认 /C/ 路径及 .tmp 后缀问题）
            src = char(archivePath);
            dst = char(outDir);
            tarCopy = '';
            workSrc = src;
            if isempty(regexp(lower(src), '\.(tar\.gz|tgz)$', 'once'))
                tarCopy = [src '.tar.gz'];
                copyfile(src, tarCopy);
                workSrc = tarCopy;
            end
            cleanCopy = onCleanup(@() Lura.safe_delete(tarCopy)); %#ok<NASGU>

            % 1) 优先尝试内置 untar（使用标准 .tar.gz 后缀）
            try
                untar(workSrc, dst);
                return;
            catch
                % 回退至系统 tar 或 Python tarfile
            end

            % 2) 回退系统 tar -xzf
            try
                cmd = sprintf('tar -xzf %s -C %s', Lura.shell_quote(workSrc), Lura.shell_quote(dst));
                [st, ~] = system(cmd);
                if st == 0
                    return;
                end
            catch
                % 继续回退 Python tarfile
            end

            % 3) 终极回退 Python 标准库 tarfile（100% 免疫 Windows/MSYS 路径格式差异）
            pyExe = Lura.resolve_python_executable();
            if ~isempty(pyExe)
                pyCode = 'import sys,tarfile; tf=tarfile.open(sys.argv[1],"r:gz"); tf.extractall(sys.argv[2]); tf.close()';
                cmd = sprintf('%s -c %s %s %s', ...
                    pyExe, Lura.shell_quote(pyCode), ...
                    Lura.shell_quote(workSrc), Lura.shell_quote(dst));
                [st, out] = system(cmd);
                if st == 0
                    return;
                end
                error('Lura:UnpackError', '解压社区库归档 %s 失败（untar / tar / python tarfile 均失败）：%s', src, strtrim(out));
            end
            error('Lura:UnpackError', '解压社区库归档 %s 失败，请检查 tar 或 Python 环境。', src);
        end
    end
end
