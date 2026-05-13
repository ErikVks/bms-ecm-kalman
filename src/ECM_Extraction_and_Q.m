% ECM.m
% Função refatorada para extrair parâmetros do ECM a partir de arquivo
% de descarga com pulsos e períodos de descanso.
%
% Uso:
%   res = ecm4cell_process(filename, opts)
%
% Inputs:
%   filename : caminho para arquivo Excel (tabela com colunas: Time, Corrente_A,
%              Media_Celula, SOC_total__)
%   opts (opcional) : struct com campos
%       .restTol (default 0.5)   - tolerância para identificar descanso (A)
%       .minPulseCurrent (default 0.5) - corrente mínima para considerar pulso (A)
%       .cn (default 2)         - capacidade nominal [Ah]
%       .plotOn (default true)  - gerar figuras
%       .ocvFitMethod (default 'spline') - 'linear'|'poly'|'spline'
%
% Saída:
%   res : struct com campos principais (time, current, voltage, soc_real,
%         idx_a, idx_b, idx_c, idx_d, R0, R1, tau, C1, ocv_soc, ocv_fit, etc.)

function res = ecm4cell_process(filename, opts)

if nargin < 2, opts = struct(); end
% Default options
if ~isfield(opts,'restTol'), opts.restTol = 0.5; end
if ~isfield(opts,'minPulseCurrent'), opts.minPulseCurrent = 0.5; end
if ~isfield(opts,'cn'), opts.cn = 2; end % [Ah]
if ~isfield(opts,'plotOn'), opts.plotOn = true; end
if ~isfield(opts,'ocvFitMethod'), opts.ocvFitMethod = 'spline'; end

% Read table with basic validation
if ~isfile(filename)
    error('Arquivo não encontrado: %s', filename);
end
data = readtable(filename);

requiredCols = {'Time','Corrente_A','Media_Celula','SOC_total__'};
for k = 1:numel(requiredCols)
    if ~ismember(requiredCols{k}, data.Properties.VariableNames)
        error('Coluna obrigatória não encontrada: %s', requiredCols{k});
    end
end

% Tempo em minutos relativo ao início
time = data.Time;
minutes = (time - time(1)) * 24 * 60;

% Sinais
current = data.Corrente_A;
voltage = data.Media_Celula;
soc     = data.SOC_total__;

% SOC real [0-1]
soc_real = soc / 100;

% Detectar períodos de descanso e pulsos (mais robusto)
restMask = abs(current) <= opts.restTol;
% Smooth mask to avoid single-sample spikes (median filter)
restMask = medfilt1(double(restMask), 5) > 0.5;

% Detect rising/falling edges of descanso -> identify transition indices
drest = diff([0; restMask(:)]);
% drest == 1 -> início de descanso (transição para descanso)
% drest == -1 -> fim de descanso (transição para carga)
idx_rest_start = find(drest == 1);
idx_rest_end   = find(drest == -1);

% Heurística para obter os índices a,b,c por pulso
% Vamos identificar "discharge pulses" como trechos entre fim de descanso e início de descanso seguintes
% Garantir consistência
if isempty(idx_rest_start) || isempty(idx_rest_end)
    error('Não foram identificadas transições descanso/descarga. Ajuste restTol.');
end

% Alinhar arrays para formatos consistentes
% Garantir que o primeiro evento seja um fim de descanso (descarga começa) quando aplicável
if idx_rest_end(1) < idx_rest_start(1)
    idx_rest_end(1) = []; % descartar término inicial incompleto
end
% garantir que índices casem
nPulses = min(length(idx_rest_end), length(idx_rest_start)-1);

if nPulses <= 0
    error('Número insuficiente de pulsos detectados. Verifique os dados e tolerâncias.');
end

% Construir idx_a (último ponto antes pulso), idx_b (primeiro ponto do pulso),
% idx_c (ponto de início do descanso subsequente)
idx_a = idx_rest_end(1:nPulses) - 1;    % ponto imediatamente antes do pulso (aprox)
idx_b = idx_rest_end(1:nPulses) + 1;    % primeiro ponto de pulso
idx_c = idx_rest_start(2:nPulses+1);    % início do descanso após pulso

% Filtrar pulses com amplitude suficiente
Ipeak = max(abs(current));
validPulse = abs(current(idx_b)) >= opts.minPulseCurrent;
idx_a = idx_a(validPulse);
idx_b = idx_b(validPulse);
idx_c = idx_c(validPulse);
nPulses = numel(idx_a);

% Preallocate idx_d
idx_d = zeros(nPulses,1);

% Calcular vd_calc e procurar amostra mais próxima entre idx_a:idx_c
for k = 1:nPulses
    vb = voltage(idx_b(k));
    vc = voltage(idx_c(k));
    vd_target = vb + 0.632*(vc - vb); % 63.2% resposta
    seg = idx_b(k):idx_c(k);
    [~, nn] = min(abs(voltage(seg) - vd_target));
    idx_d(k) = seg(nn);
end

% Cálculos elétricos
I = max(abs(current)); % assume pulso de -I
a = voltage(idx_a);
b = voltage(idx_b);
c = voltage(idx_c);

tb = minutes(idx_b)*60; % segundos
td = minutes(idx_d)*60;

R0 = (b - a) ./ I;
R1 = (c - b) ./ I;
tau = td - tb; % tempo de relaxação [s]
C1 = tau ./ R1;

% OCV-SOC: construir vetor a partir de pontos em descanso (idx_rest_start)
ocv_points_idx = idx_rest_start;
ocv = voltage(ocv_points_idx);
% Determinar SOCs correspondentes — se seu arquivo tiver reads a cada 10%, adaptar
% Aqui fazemos ajuste flexível: usamos soc_real nos mesmos índices
ocv_soc = soc_real(ocv_points_idx);

% Ordenar por SOC crescente (0..1)
[ocv_soc_sorted, ii] = sort(ocv_soc, 'ascend');
ocv_sorted = ocv(ii);

% Fazer o fit/interpolação
switch lower(opts.ocvFitMethod)
    case 'linear'
        ocv_fit = @(x) interp1(ocv_soc_sorted, ocv_sorted, x, 'linear', 'extrap');
    case 'poly'
        p = polyfit(ocv_soc_sorted, ocv_sorted, min(5,length(ocv_sorted)-1));
        ocv_fit = @(x) polyval(p, x);
    otherwise % spline por padrão
        ocv_fit = @(x) interp1(ocv_soc_sorted, ocv_sorted, x, 'pchip', 'extrap');
end

% Calcular reta local b1,b0 em cada intervalo (apenas para compatibilidade com seu fluxo)
n_ocv_intervals = max(1,length(ocv_sorted)-1);
b1 = zeros(n_ocv_intervals,1);
b0 = zeros(n_ocv_intervals,1);
for k = 1:n_ocv_intervals
    x1 = ocv_soc_sorted(k);
    x2 = ocv_soc_sorted(k+1);
    y1 = ocv_sorted(k);
    y2 = ocv_sorted(k+1);
    b1(k) = (y2 - y1) / (x2 - x1);
    b0(k) = y1 - b1(k)*x1;
end

% Observability / observer design exemplo (mantive a sequência lógica)
% Parâmetros para montar matrizes (exemplo com índice 4 se existir)
idxRef = min(4, nPulses);
A1 = -1/(R1(idxRef)*C1(idxRef));
Cn = opts.cn;
B1 = -1/C1(idxRef);
B2 = 1/(3600*Cn);

A = [A1 0; 0 0];
B = [B1; B2];
Cmat = [-1 b1(max(1,min(end,idxRef)))];
D = R0(idxRef);

% Projeto rápido de observador via acker (opção)
try
    polo_obs = [10*A1 10*A1];
    H = acker(A', Cmat', polo_obs)';
catch
    H = [];
end

% Agrupar saída
res = struct();
res.time = minutes;
res.current = current;
res.voltage = voltage;
res.soc_real = soc_real;

res.idx_a = idx_a;
res.idx_b = idx_b;
res.idx_c = idx_c;
res.idx_d = idx_d;

res.R0 = R0;
res.R1 = R1;
res.tau = tau;
res.C1 = C1;

res.ocv_soc = ocv_soc_sorted;
res.ocv = ocv_sorted;
res.ocv_fit = ocv_fit;
res.b1 = b1;
res.b0 = b0;

res.A = A;
res.B = B;
res.C = Cmat;
res.D = D;
res.H = H;

% Plots
if opts.plotOn
    figure('Name','Corrente e Transições','NumberTitle','off');
    subplot(2,1,1);
    plot(minutes, current, 'LineWidth', 1.2); hold on;
    stairs(minutes(restMask>0), current(restMask>0), 'r', 'LineWidth', 1);
    ylabel('Corrente (A)');
    legend('Corrente Medida','Descanso (mask)');
    ylim([-max(abs(current))*1.2, max(abs(current))*0.2]);
    grid on;
    set(gca, 'FontSize', 12, 'XTickLabel', []);
    
    subplot(2,1,2);
    plot(minutes, voltage, 'LineWidth', 1.2); hold on;
    plot(minutes(res.idx_c), voltage(res.idx_c), 'ks', 'MarkerFaceColor', 'k'); % descansos
    ylabel('Tensão (V)');
    xlabel('Tempo (min)');
    ylim([min(voltage)-0.05 max(voltage)+0.05]);
    grid on;
    set(gca, 'FontSize', 12);
    
    figure('Name','OCV-SOC','NumberTitle','off');
    xs = linspace(0,1,101);
    plot(res.ocv_soc, res.ocv, 'ko','MarkerFaceColor','k'); hold on;
    plot(xs, res.ocv_fit(xs), 'b-', 'LineWidth', 1.2);
    ylabel('Tensão (V)');
    xlabel('SOC');
    title('OCV-SOC');
    grid on;
    xlim([0 1]);
end

end