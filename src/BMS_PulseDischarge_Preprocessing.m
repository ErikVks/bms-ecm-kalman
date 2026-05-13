% BMS_PulseDischarge_Preprocessing_v4_patched.m
% Versão v4 patched - script completo e robusto para processamento de
% descarga por pulsos: detecção de repouso/pulso, estimação OCV, R0/R1/C1,
% e cálculo de Q (Jacobiano + Monte-Carlo).
%
% Principais melhorias nesta versão:
% - Seleção segura de pulso válido para ponto de operação (evita NaN/Inf em p_vec)
% - ecm_f_discreto robusta (tratamento de NaN/Inf/valores próximos a zero)
% - computeQ_jac com checagens que abortam com mensagem clara se fhandle falhar
% - detectRestPulse_auto integrada para detecção mais robusta (suavização + k-means)
%
% Instruções:
% - Coloque seu arquivo Excel em data/ com o nome 'DescargaPulsos_10.xlsx' ou ajuste a variável 'filename' abaixo.
% - Abra o arquivo no MATLAB Editor, salve e rode.
%
% Autor: adaptado para ErikVks — 2026 (patched)
clearvars; close all; clc;

%% ----------------- CONFIGURAÇÃO ------------------------------------
filename = fullfile('data','Discharge_Pulse.xlsx');  % ajuste se necessário
% detecção:
unitHints.current = 'auto';   % 'auto' | 'A' | 'mA'
unitHints.voltage = 'auto';   % 'auto' | 'V' | 'mV'
smoothWindow_s = 10;          % suavização movmedian (s) - ajuste (5..15)
minRest_min = 3;              % duração mínima de repouso (min) - seus repousos 3..10 min
minPulse_min = 1;             % duração mínima de pulso (min)
% parâmetros do modelo / Q:
Cn_default = 2;               % Ah, capacidade nominal fallback
Nsamples_MC = 3000;           % amostras Monte-Carlo
saveOutputs = true;           % salva CSV/MAT
% ---------------------------------------------------------------------

%% ----------------- LEITURA DO ARQUIVO -------------------------------
if ~isfile(filename)
    error('Arquivo não encontrado: %s', filename);
end
opts = detectImportOptions(filename,'PreserveVariableNames',true);
T = readtable(filename, opts);
fprintf('Colunas detectadas: %s\n', strjoin(T.Properties.VariableNames, ', '));

%% ----------------- LOCALIZAR COLUNAS -------------------------------
% tenta múltiplos nomes conforme sua descrição original
candidatesCurrent = {'Corrente_mA','Corrente_mA ','Corrente','Corrente_A','Corrente_A '};
currentName = '';
for k=1:numel(candidatesCurrent)
    if ismember(candidatesCurrent{k}, T.Properties.VariableNames)
        currentName = candidatesCurrent{k}; break;
    end
end
if isempty(currentName), error('Coluna de corrente não encontrada (ex.: Corrente_mA / Corrente).'); end
currentVar = T.(currentName);

candidatesVoltage = {'Media_Celula','Media_Celula ','Tensao_total_mV','Tensao_total_V','Tensao_total_mV '};
voltageName = '';
for k=1:numel(candidatesVoltage)
    if ismember(candidatesVoltage{k}, T.Properties.VariableNames)
        voltageName = candidatesVoltage{k}; break;
    end
end
if isempty(voltageName), error('Coluna de tensão não encontrada (Media_Celula / Tensao_total_*).'); end
voltageVar = T.(voltageName);

% tempo
timeName = '';
for nm = {'Time','TimeGreenwich','Timestamp'}
    if ismember(nm{1}, T.Properties.VariableNames)
        timeName = nm{1}; break;
    end
end
if isempty(timeName), error('Nenhuma coluna de tempo encontrada (Time/TimeGreenwich/Timestamp).'); end
Time_col = T.(timeName);

% SOC se presente
SOC_var = [];
for nm = {'SOC_total_%','SOC_total__','SOC_total_% '}
    if ismember(nm{1}, T.Properties.VariableNames)
        SOC_var = T.(nm{1}); break;
    end
end

%% ----------------- PROCESSAR TEMPO ---------------------------------
try
    if isdatetime(Time_col)
        time_dt = Time_col;
    elseif isnumeric(Time_col)
        time_dt = datetime(Time_col,'ConvertFrom','datenum');
    else
        time_dt = datetime(Time_col, 'InputFormat', 'auto');
    end
catch
    error('Falha ao converter coluna de tempo para datetime.');
end
minutes_vec = minutes(time_dt - time_dt(1)); % minutos
time_s = minutes_vec * 60;                   % segundos
time_s = time_s(:);

%% ----------------- UNIDADES: DECISÃO E CONVERSÃO --------------------
[current, cflag] = detectAndConvertSimple(currentVar, unitHints.current, currentName, 'current');
[voltage, vflag] = detectAndConvertSimple(voltageVar, unitHints.voltage, voltageName, 'voltage');

current = current(:);
voltage = voltage(:);
if ~isempty(SOC_var), soc = SOC_var(:)/100; else soc = NaN(size(current)); end

%% -------------- DETECÇÃO ROBUSTA (detectRestPulse_auto) -------------
[isRest, isPulse, startsRest, endsRest, startsPulse, endsPulse] = ...
    detectRestPulse_auto(current, time_s, 'unitHintCurrent', unitHints.current, ...
    'smoothWindow_s', smoothWindow_s, 'minRest_min', minRest_min, 'minPulse_min', minPulse_min, 'plotResult', true);

% construir estatísticas de repouso a partir de startsRest/endsRest
nSeg = numel(startsRest);
seg_idx = (1:nSeg)';
seg_meanV = NaN(nSeg,1); seg_stdV = NaN(nSeg,1); seg_varV = NaN(nSeg,1);
seg_start_time = NaN(nSeg,1); seg_end_time = NaN(nSeg,1);
allRestIdx = false(size(voltage));
for k=1:nSeg
    ix = startsRest(k):endsRest(k);
    seg_meanV(k) = mean(voltage(ix),'omitnan');
    seg_stdV(k) = std(voltage(ix),0);
    seg_varV(k) = var(voltage(ix),0);
    seg_start_time(k) = time_s(ix(1))/60; seg_end_time(k) = time_s(ix(end))/60;
    allRestIdx(ix) = true;
end
seg_stats = table(seg_idx, startsRest(:), endsRest(:), (endsRest(:)-startsRest(:)+1), seg_start_time, seg_end_time, seg_meanV, seg_stdV, seg_varV, ...
    'VariableNames', {'segment','start_idx','end_idx','nPoints','start_min','end_min','meanV','stdV','varV'});

restVals = voltage(allRestIdx);
if isempty(restVals)
    R_var_concat = NaN; R_std_concat = NaN;
else
    R_var_concat = var(restVals,0);
    R_std_concat = std(restVals,0);
end

if saveOutputs
    writetable(seg_stats, 'rest_segments_stats.csv');
    restSamples = table(time_s(allRestIdx)/60, voltage(allRestIdx), current(allRestIdx), 'VariableNames', {'time_min','voltage_V','current_A'});
    writetable(restSamples, 'rest_samples.csv');
    fprintf('Salvei rest_segments_stats.csv e rest_samples.csv\n');
end
fprintf('R (variância concatenada em V^2) = %g; std = %g V\n', R_var_concat, R_std_concat);

%% -------------- OCV estimado a partir dos repousos -------------------
ocv = seg_meanV;
if ~all(isnan(soc))
    seg_soc = NaN(nSeg,1);
    for k=1:nSeg, seg_soc(k) = mean(soc(startsRest(k):endsRest(k)),'omitnan'); end
else
    seg_soc = linspace(1,0,nSeg)';
end
[seg_soc_sorted, sidx] = sort(seg_soc,'descend'); ocv_sorted = ocv(sidx);
figure; plot(seg_soc_sorted, ocv_sorted, '-o','LineWidth',1.2); grid on; xlabel('SOC (pu)'); ylabel('OCV (V)');

%% -------------- ESTIMAÇÃO R0, R1, C1 POR PULSO -----------------------
nPulses = numel(startsPulse);
R0_list = []; R1_list = []; C1_list = []; tau_list = [];
N = numel(current);

for p = 1:nPulses
    b = startsPulse(p); a = max(1, b-1);
    c = endsPulse(p) + 1;
    if c > N, continue; end
    Va = voltage(a); Vb = voltage(b); Vc = voltage(c);
    I_pulse = max(abs(current(b:endsPulse(p))));
    if I_pulse == 0, continue; end
    R0p = (Vb - Va) / I_pulse;
    R1p = (Vc - Vb) / I_pulse;
    vd_target = Vb + 0.632 * (Vc - Vb);
    [~, nearest_rel] = min(abs(voltage(b:endsPulse(p)) - vd_target));
    id = b - 1 + nearest_rel;
    tb = time_s(b); td = time_s(id);
    tau_p = abs(tb - td);
    if abs(R1p) < 1e-12, C1p = NaN; else C1p = tau_p / R1p; end
    R0_list(end+1,1) = R0p; R1_list(end+1,1) = R1p; C1_list(end+1,1) = C1p; tau_list(end+1,1) = tau_p;
end

R0 = R0_list(:); R1 = R1_list(:); C1 = C1_list(:); tau = tau_list(:);
if saveOutputs, save('R_params.mat','R0','R1','C1','tau'); fprintf('Salvei R_params.mat\n'); end

% mostrar primeiros valores para debug
fprintf('Primeiros R0 (até 10): %s\n', mat2str(R0(1:min(10,end))'));
fprintf('Primeiros R1 (até 10): %s\n', mat2str(R1(1:min(10,end))'));
fprintf('Primeiros C1 (até 10): %s\n', mat2str(C1(1:min(10,end))'));

%% ----- Escolher pulso válido para ponto de operação (protegido) -----
validIdx = find(isfinite(R0) & isfinite(R1) & isfinite(C1) & abs(R1) > 1e-12 & abs(C1) > 1e-12);
if isempty(validIdx)
    error(['Nenhum pulso com parâmetros válidos encontrados para calcular Q. ' ...
           'Verifique detecção de pulsos (minRest_min/minPulse_min) e os valores de R1/C1.']);
end
prefIndex = min(4, numel(validIdx));
idx_ref = validIdx(prefIndex);
p_R0 = R0(idx_ref); p_R1 = R1(idx_ref); p_C1 = C1(idx_ref);
p_vec = [p_R0; p_R1; p_C1];
fprintf('Usando pulso válido #%d (índice %d) para ponto de operação: R0=%.6g, R1=%.6g, C1=%.6g\n', ...
        prefIndex, idx_ref, p_R0, p_R1, p_C1);

%% -------------- MONTAR SISTEMA E ESTIMAR Q ---------------------------
A1 = -1/(p_R1 * p_C1); B1 = -1/(p_C1); B2 = 1/(3600 * Cn_default);
A = [A1 0; 0 0]; B = [B1; B2];
if numel(ocv_sorted) >= 2
    b1_est = (ocv_sorted(2) - ocv_sorted(1)) / (seg_soc_sorted(2) - seg_soc_sorted(1));
else
    b1_est = 0;
end
C = [-1 b1_est]; D = p_R0;
sys_ref.A=A; sys_ref.B=B; sys_ref.C=C; sys_ref.D=D;

% ponto de operação
x0 = [0; 0.40];
p_std = 0.10 * abs(p_vec);
if numel(time_s) > 1, Ts = median(diff(time_s)); else Ts = 1.0; end
f = @(x,u,p) ecm_f_discreto(x,u,p,Ts,Cn_default);
I0 = max(abs(current));

% computeQ_jac protegido
Q_jac = computeQ_jac(f, x0, I0, p_vec, p_std);
Q_mc  = computeQ_mc(f, x0, I0, p_vec, p_std, Nsamples_MC);

if saveOutputs, save('Q_estimates.mat','Q_jac','Q_mc'); fprintf('Salvei Q_estimates.mat\n'); end

%% -------------- PLOTS FINAIS E SALVAMENTO ---------------------------
figure;
subplot(3,1,1); plot(time_s/60, voltage, '-k'); hold on;
scatter(time_s(allRestIdx)/60, voltage(allRestIdx), 20, 'g','filled'); ylabel('V'); title('Tensão e pontos de repouso'); grid on;
subplot(3,1,2); plot(R0,'-o'); ylabel('R0 (Ohm)'); title('R0 por pulso'); grid on;
subplot(3,1,3); plot(C1,'-o'); ylabel('C1 (F)'); xlabel('pulso #'); title('C1 por pulso'); grid on;

summary_table = table((1:numel(R0))', R0, R1, C1, tau, 'VariableNames', {'pulse','R0','R1','C1','tau_s'});
if saveOutputs, writetable(summary_table, 'pulse_R_params.csv'); fprintf('Salvei pulse_R_params.csv\n'); end

fprintf('Processamento concluído.\n');

%% ----------------- FUNÇÕES LOCAIS ----------------------------------
function [out, flagConverted] = detectAndConvertSimple(col, hint, colName, kind)
    out = col;
    flagConverted = false;
    medval = median(abs(col(~isnan(col))));
    lname = lower(colName);
    if ~strcmpi(hint,'auto')
        if strcmpi(hint,'mA') || strcmpi(hint,'mV')
            out = col/1e3; flagConverted = true; return;
        else
            return;
        end
    end
    if contains(lname,'ma') || contains(lname,'m_a')
        out = col/1e3; flagConverted = true; fprintf('Coluna %s indica mA -> convertendo\n', colName); return;
    elseif contains(lname,'mv') || contains(lname,'m_v')
        out = col/1e3; flagConverted = true; fprintf('Coluna %s indica mV -> convertendo\n', colName); return;
    elseif contains(lname,' a') || contains(lname,'_a') || endsWith(lname,'a')
        return;
    elseif contains(lname,' v') || contains(lname,'_v') || endsWith(lname,'v')
        return;
    end
    if strcmpi(kind,'current')
        if medval > 10
            out = col/1e3; flagConverted = true; fprintf('Heurística: med(|current|)=%.3g -> convertendo mA->A\n', medval);
        else
            fprintf('Heurística: med(|current|)=%.3g -> assumindo A\n', medval);
        end
    else
        if medval > 50
            out = col/1e3; flagConverted = true; fprintf('Heurística: med(|voltage|)=%.3g -> convertendo mV->V\n', medval);
        else
            fprintf('Heurística: med(|voltage|)=%.3g -> assumindo V\n', medval);
        end
    end
end

function [isRest, isPulse, startsRest, endsRest, startsPulse, endsPulse] = detectRestPulse_auto(current, time_s, varargin)
    p = inputParser;
    addParameter(p,'unitHintCurrent','auto');
    addParameter(p,'smoothWindow_s',5);
    addParameter(p,'minRest_min',3);
    addParameter(p,'minPulse_min',1);
    addParameter(p,'plotResult',true);
    parse(p,varargin{:});
    opts = p.Results;

    current = current(:); time_s = time_s(:);
    N = numel(current);
    if numel(time_s) > 1, dt = median(diff(time_s)); else dt = 1; end

    med_abs = median(abs(current(~isnan(current))));
    converted = false;
    if strcmpi(opts.unitHintCurrent,'mA')
        current = current/1e3; converted = true;
    elseif strcmpi(opts.unitHintCurrent,'A')
        % no-op
    else
        if med_abs > 10
            current = current/1e3; converted = true;
        end
    end
    fprintf('detectRestPulse_auto: med(|I|)=%.3g -> converted=%d\n', med_abs, converted);

    smooth_w = max(1, round(opts.smoothWindow_s / max(dt,1e-6)));
    cur_s = movmedian(current, smooth_w);

    abs_cur = abs(cur_s);
    if all(abs_cur==0)
        warning('Sinal de corrente totalmente zero.');
        isRest = true(N,1); isPulse = ~isRest;
    else
        try
            [idx, Cc] = kmeans(abs_cur,2,'Replicates',5,'MaxIter',200);
            [~, sortedCidx] = sort(Cc);
            restCluster = sortedCidx(1);
            isRest = (idx == restCluster);
        catch
            thr = prctile(abs_cur,40);
            isRest = abs_cur <= thr;
            fprintf('kmeans falhou -> usando limiar percentile 40 (thr=%.4g)\n', thr);
        end
        isPulse = ~isRest;
    end

    minRestPts = max(1, ceil(opts.minRest_min * 60 / max(dt,1e-6)));
    minPulsePts = max(1, ceil(opts.minPulse_min * 60 / max(dt,1e-6)));

    isRest = removeShortRuns(isRest, minRestPts);
    isRest = ~removeShortRuns(~isRest, minPulsePts);
    isPulse = ~isRest;

    d = diff([0; isRest(:); 0]);
    startsRest = find(d==1); endsRest = find(d==-1)-1;
    d2 = diff([0; isPulse(:); 0]);
    startsPulse = find(d2==1); endsPulse = find(d2==-1)-1;

    if opts.plotResult
        figure;
        subplot(2,1,1);
        plot(time_s/60, current, '-k'); hold on;
        plot(time_s/60, cur_s, '-b','LineWidth',1);
        ylims = ylim;
        for k=1:numel(startsRest)
            x1 = time_s(startsRest(k))/60; x2 = time_s(endsRest(k))/60;
            patch([x1 x2 x2 x1],[ylims(1) ylims(1) ylims(2) ylims(2)],[0.9 1 0.9],'EdgeColor','none','FaceAlpha',0.4);
        end
        legend('current','smoothed','Rest segments'); xlabel('Tempo (min)'); ylabel('I (A)'); title('Detecção Rest/Pulse'); grid on;
        subplot(2,1,2);
        plot(time_s/60, abs_cur, '-k'); hold on;
        scatter(time_s(isPulse)/60, abs_cur(isPulse), 6, 'r','filled');
        scatter(time_s(isRest)/60, abs_cur(isRest), 6, 'g','filled');
        xlabel('Tempo (min)'); ylabel('|I| (A)'); legend('abs(I)','pulse','rest'); grid on;
    end

    function mask2 = removeShortRuns(mask, minPts)
        mask2 = mask;
        dmask = diff([0; mask2(:); 0]);
        s = find(dmask==1);
        e = find(dmask==-1)-1;
        for ii=1:numel(s)
            len = e(ii)-s(ii)+1;
            if len < minPts
                mask2(s(ii):e(ii)) = false;
            end
        end
    end
end

function Qjac = computeQ_jac(fhandle, x0, u0, p_vec, p_std)
    np = numel(p_vec);
    xnom = fhandle(x0, u0, p_vec);
    if any(~isfinite(xnom))
        error('computeQ_jac: fhandle retornou NaN/Inf para o ponto nominal. Verifique p_vec: %s', mat2str(p_vec'));
    end
    nx = numel(xnom);
    Covp = diag((p_std(:)).^2);
    Jp = zeros(nx, np);
    for j=1:np
        epsj = p_std(j);
        if epsj == 0, epsj = max(abs(p_vec(j))*1e-6, 1e-9); end
        dp = zeros(np,1); dp(j) = epsj;
        xup = fhandle(x0, u0, p_vec + dp);
        if any(~isfinite(xup))
            error('computeQ_jac: fhandle retornou NaN/Inf ao variar parâmetro %d. Ajuste p_std/p_vec.', j);
        end
        Jp(:,j) = (xup - xnom) / epsj;
    end
    Qjac = Jp * Covp * Jp.';
    Qjac = (Qjac + Qjac.')/2;
end

function Qmc = computeQ_mc(fhandle, x0, u0, p_vec, p_std, Nsamples)
    np = numel(p_vec);
    nx = numel(fhandle(x0,u0,p_vec));
    X = zeros(nx, Nsamples);
    for k = 1:Nsamples
        p_k = p_vec + (p_std .* randn(np,1));
        X(:,k) = fhandle(x0,u0,p_k);
    end
    xnom = fhandle(x0,u0,p_vec);
    diffs = X - xnom;
    Qmc = cov(diffs.','omitrows');
    Qmc = (Qmc + Qmc.')/2;
end

function x_next = ecm_f_discreto(x,u,p,Ts,Cn)
    R0p = p(1); R1p = p(2); C1p = p(3);
    if ~isfinite(R0p) || ~isfinite(R1p) || ~isfinite(C1p)
        warning('ecm_f_discreto: parâmetro p contém NaN/Inf. Substituindo por fallback.');
        if ~isfinite(R0p), R0p = max(1e-3, nanmedian(p(~isnan(p)))); end
        if ~isfinite(R1p), R1p = max(1e-3, abs(R0p)/10); end
        if ~isfinite(C1p), C1p = max(1e-3, 100); end
    end
    if abs(R1p) < 1e-12 || abs(C1p) < 1e-12
        warning('ecm_f_discreto: R1 or C1 muito pequeno. Aplicando small-epsilon para evitar divisão por zero.');
        R1p = sign(R1p)*max(abs(R1p), 1e-6);
        C1p = sign(C1p)*max(abs(C1p), 1e-6);
    end
    A1 = -1/(R1p * C1p);
    B1 = -1/(C1p);
    B2 = 1/(3600 * Cn);
    Acont = [A1 0; 0 0];
    Bcont = [B1; B2];
    if any(~isfinite(Acont(:))) || any(~isfinite(Bcont(:)))
        warning('ecm_f_discreto: Acont/Bcont contém não-finitos. Retornando estado inalterado.');
        x_next = x; return;
    end
    try
        sys = ss(Acont, Bcont, eye(2), zeros(2,1));
        sysd = c2d(sys, Ts, 'zoh');
        Ad = sysd.A; Bd = sysd.B;
        x_next = Ad * x + Bd * u;
    catch ME
        warning('ecm_f_discreto: falha em ss/c2d: %s. Retornando estado inalterado.', ME.message);
        x_next = x;
    end
end