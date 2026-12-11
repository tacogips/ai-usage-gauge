import { dashboardFetch } from "./desktopTransport";

export interface MetricRow {
  date: string;
  agent: string;
  model: string;
  costUSD: number;
  inputTokens: number;
  outputTokens: number;
  cacheCreationTokens: number;
  cacheReadTokens: number;
  totalTokens: number;
  machine: string;
  directory?: string;
}
export type MetricKey = "costUSD" | "totalTokens" | "inputTokens" | "outputTokens" | "cacheReadTokens" | "cacheCreationTokens";
export interface MetricTotals extends Omit<MetricRow, "date" | "agent" | "model" | "machine"> {}
export interface MachineScope {
  requested: string;
  dataDisposition: "current" | "historical";
  includedMachineIds: string[];
  staleMachineIds: string[];
  unavailableMachineIds: string[];
  excludedFromCurrentTotalsMachineIds: string[];
  machineAvailability: MachineAvailability[];
  lastHourDataGaps: MachineDataGap[];
  evaluatedAt: string;
  generatedAt?: string;
}
export interface MachineAvailability {
  machine: string; available: boolean; unavailableSince?: string;
  reasonCode: string;
}
export interface MachineDataGap {
  machine: string; startAt: string; endAt: string; reasonCode: string;
}
export interface MachineLatestEvent {
  machine: string; latestEventAt?: string;
  markerState: "observed" | "noEvent" | "stale" | "unavailable";
  inLastHour: boolean;
  dataQuality?: "timestamped" | "sessionEstimated";
}
export interface RangeLoadProgress {
  requestedStart?: string;
  requestedEnd?: string;
  completed: number;
  total: number;
  isLoading: boolean;
  isPartial: boolean;
  failedMachineIds: string[];
}
export interface MetricsResponse {
  range: string; rows: MetricRow[]; totals: MetricTotals; scope: MachineScope;
  rangeLoad?: RangeLoadProgress;
}
export interface CostRow {
  timestamp: string; agent: string; model: string; costUSD: number;
  inputTokens: number; outputTokens: number; cacheCreationTokens: number;
  cacheReadTokens: number; totalTokens: number;
  dataQuality: "timestamped" | "sessionEstimated" | "daily";
  machine: string;
  directory?: string;
  effort?: string;
}
export interface CostSeriesResponse {
  range: string;
  granularity: "15min" | "hourly" | "6hour" | "daily";
  timelineStart?: string;
  timelineEndExclusive?: string;
  rows: CostRow[];
  totalUSD: number;
  scope: MachineScope;
  machineLatestEvents: MachineLatestEvent[];
  rangeLoad?: RangeLoadProgress;
}
export interface BudgetResponse {
  budgetUSD?: number; spentUSD: number; remainingUSD?: number; overageUSD: number;
  usagePercentage?: number; visualFraction?: number; resetCycle: string; activeBoundaryAt: string;
  refreshIntervalSeconds: number;
  scope: MachineScope;
}
export interface LoadStatusResponse {
  phase: "idle" | "loadingWeek" | "loadingHistory" | "loadingRange" | "refreshing" | "ready" | "failed";
  message: string;
  completed: number;
  total: number;
  isLoading: boolean;
  requested: string;
  machines: Array<{
    id: string; phase: LoadStatusResponse["phase"]; message: string;
    completed: number; total: number; isLoading: boolean;
    coverageStart?: string; requestedCoverageStart?: string; requestedCoverageEnd?: string;
  }>;
}
export type PieChartID = "budget" | "claude5h" | "claudeWeekly" | "claudeCredit" | "codex5h" | "codexWeekly" | "codexCredit" | "gemini5h" | "geminiWeekly" | "kiroCredit" | "muse5h" | "museWeekly";
export interface RateLimitWindow {
  kind: "fiveHour" | "weekly" | "other"; windowSeconds: number; usedPercent: number;
  remainingPercent: number; resetsAt?: string | null;
}
export interface RateLimitCredits {
  unit: "usd" | "credits"; enabled: boolean; unlimited: boolean; used?: number | null;
  limit?: number | null; balance?: number | null; usedPercent?: number | null; resetsAt?: string | null;
}
export interface ProviderRateLimits {
  provider: "claude" | "codex" | "gemini" | "kiro" | "muse"; status: "ok" | "stale" | "unauthorized" | "unavailable";
  errorCode?: string | null; message?: string | null; planType?: string | null;
  fetchedAt?: string | null; stale: boolean; fiveHour?: RateLimitWindow | null;
  weekly?: RateLimitWindow | null; otherWindows: RateLimitWindow[]; credits?: RateLimitCredits | null;
}
export interface RateLimitsResponse { generatedAt: string; scope: "local"; providers: ProviderRateLimits[] }
export interface DashboardUIState {
  pieCharts?: PieChartID[];
  hiddenPieRatios?: PieChartID[];
  range: "recent12h" | "today" | "yesterday" | "week" | "month" | "custom";
  customStart: string;
  customEnd: string;
  selectedModels: string[];
  selectedAgents: string[];
  selectedMachines: string[];
  granularity: "15min" | "hourly" | "6hour" | "daily";
  chartMetric: "costUSD" | "totalTokens" | "inputTokens" | "outputTokens" | "cacheReadTokens" | "cacheCreationTokens";
  stackBy: "model" | "machine" | "subdirectory" | "modelEffort";
  sidebarCollapsed?: boolean;
  headerCollapsed?: boolean;
}
export interface DashboardUIStateResponse { state?: DashboardUIState }
export interface SSHConnection {
  host: string; port: number; user: string; identityFile?: string;
  extraOptions: string[]; remoteCcusagePath: string;
  proxy?: SSHProxy;
}
export type SSHProxy =
  | { kind: "direct" }
  | { kind: "jump"; host: string; port: number; user: string; identityFile?: string; knownHostsFile?: string }
  | { kind: "command"; executable: string };
export interface Machine {
  id: string; displayName: string; kind: "local" | "ssh"; enabled: boolean; ssh?: SSHConnection;
  codexSessionDirs: string[];
  claudeConfigDirs: string[];
  includeDefaultCodexDir: boolean;
  includeDefaultClaudeDir: boolean;
}
export interface MachineStatus {
  id: string; displayName: string; kind: "local" | "ssh"; enabled: boolean;
  collectionState: "disabled" | "neverCollected" | "healthy" | "stale" | "error";
  snapshotAvailable: boolean; collectionInProgress: boolean; stale: boolean;
  coverageStart?: string; snapshotGeneratedAt?: string; lastAttemptAt?: string;
  lastSuccessAt?: string; consecutiveFailureCount: number; unavailableSince?: string;
  staleSince?: string; lastErrorAt?: string;
  lastError?: SanitizedDiagnostic; lastHourDataGap?: { startAt: string; endAt: string };
  refreshIntervalSeconds: number;
}
export interface SanitizedDiagnostic {
  code: string; message: string; detail?: string; remediation?: string;
}
export interface MachineConnectionTestResponse {
  machine: string; status: "reachable" | "failed"; testedAt: string;
  diagnostic?: SanitizedDiagnostic;
}
export interface MachineRefreshResponse {
  status: "ok" | "failed"; requested: string; refreshedMachineIds: string[];
  failedMachineIds: string[]; generatedAt: string; diagnostic?: SanitizedDiagnostic;
}
export interface AvailabilityErrorResponse {
  error: string | { code: string; message: string };
  machine?: string; collectionState?: MachineStatus["collectionState"];
  refreshIntervalSeconds?: number; scope?: MachineScope;
  machineLatestEvents?: MachineLatestEvent[];
  requestedCoverageStart?: string;
  availableCoverageStart?: string;
}
export interface MachinesResponse {
  machines: Machine[];
  metadataCleanupPendingMachineIds?: string[];
}
export interface MachineSubdirectories {
  machine: string;
  directories: string[];
  names?: Record<string, string>;
}
export interface SubdirectoriesResponse {
  machines: MachineSubdirectories[];
}
export interface DirectoryNameRequest {
  machine: string;
  directory: string;
  name: string | null;
}
export interface DirectoryNameResponse extends DirectoryNameRequest {
  status: "ok";
}
export interface ChartColorScheme { machines: Record<string, string>; models: Record<string, string> }
export interface ChartColorsResponse { light: ChartColorScheme; dark: ChartColorScheme }
export interface MachineStatusResponse { requested: string; generatedAt: string; machines: MachineStatus[] }
export const dashboardRequestTimeoutMilliseconds = 120_000;

export async function getJSON<T>(path: string): Promise<T> {
  return requestJSON<T>(path);
}

export async function requestJSON<T>(
  path: string,
  init: RequestInit = {},
  timeoutMilliseconds = dashboardRequestTimeoutMilliseconds,
): Promise<T> {
  const controller = new AbortController();
  let timedOut = false;
  const abortFromCaller = () => controller.abort(init.signal?.reason);
  if (init.signal?.aborted) abortFromCaller();
  else init.signal?.addEventListener("abort", abortFromCaller, { once: true });
  const timer = globalThis.setTimeout(() => {
    timedOut = true;
    controller.abort();
  }, Math.max(1, timeoutMilliseconds));

  try {
    const response = await dashboardFetch(path, { ...init, signal: controller.signal });
    if (!response.ok) {
      const payload = await response.json().catch(() => ({}));
      const message = typeof payload?.error === "string"
        ? payload.error
        : payload?.error?.message ?? `Request failed (${response.status})`;
      throw new DashboardRequestError(response.status, message, payload);
    }
    if (response.status === 204) return undefined as T;
    return await response.json() as T;
  } catch (error) {
    if (timedOut) throw new DashboardRequestTimeoutError(timeoutMilliseconds);
    throw error;
  } finally {
    globalThis.clearTimeout(timer);
    init.signal?.removeEventListener("abort", abortFromCaller);
  }
}

export class DashboardRequestError<T = unknown> extends Error {
  constructor(
    public readonly status: number,
    message: string,
    public readonly payload: T,
  ) {
    super(message);
    this.name = "DashboardRequestError";
  }
}

export class DashboardRequestTimeoutError extends Error {
  constructor(public readonly timeoutMilliseconds: number) {
    super(`Dashboard request timed out after ${Math.ceil(timeoutMilliseconds / 1_000)} seconds.`);
    this.name = "DashboardRequestTimeoutError";
  }
}

export function mutationJSON<T>(path: string, init: RequestInit = {}): Promise<T> {
  const headers = new Headers(init.headers);
  headers.set("X-AI-Usage-Gauge-Mutation", "1");
  if (init.body != null) headers.set("Content-Type", "application/json");
  return requestJSON<T>(path, { ...init, headers });
}

export function renameSubdirectory(
  request: DirectoryNameRequest,
): Promise<DirectoryNameResponse> {
  return mutationJSON<DirectoryNameResponse>("/api/subdirectories/name", {
    method: "PUT",
    body: JSON.stringify(request),
  });
}
