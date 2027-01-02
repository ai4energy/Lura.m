classdef ProbeClass
    % Ai4Energy Lura.m 探针类：检查 MWORKS.Syslab (TyMLang) / GNU Octave 是否支持 classdef / 属性 / 实例方法 / 静态方法
    % 维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）

    properties
        Value = 1
    end

    methods
        function obj = ProbeClass(v)
            if nargin > 0
                obj.Value = v;
            end
        end

        function out = doubleIt(obj)
            out = obj.Value * 2;
        end
    end

    methods (Static)
        function s = hello()
            s = 'ok';
        end

        function out = add(a, b)
            out = a + b;
        end
    end
end
