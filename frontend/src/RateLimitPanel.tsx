import { For, Show, createSignal, onCleanup, onMount, type Accessor } from "solid-js";
import type { PieChartID, RateLimitsResponse } from "./api";
import { formatCredits, formatResetCompact, isCreditChart, rateLimitCreditsFor, rateLimitStatusLabel, rateLimitWindowFor } from "./rateLimits";

export function RateLimitPanel(props: {
  response: Accessor<RateLimitsResponse | undefined>; error: boolean; selection: Accessor<PieChartID[]>;
}) {
  const [now, setNow] = createSignal(new Date());
  onMount(() => {
    const timer = window.setInterval(() => setNow(new Date()), 30_000);
    onCleanup(() => window.clearInterval(timer));
  });
  const providers: [string, [string, PieChartID][]][] = [
    ["Claude Code", [["Weekly", "claudeWeekly"], ["5h", "claude5h"], ["Credit", "claudeCredit"]]],
    ["Codex", [["Weekly", "codexWeekly"], ["5h", "codex5h"], ["Credit", "codexCredit"]]],
    ["Gemini", [["Weekly", "geminiWeekly"], ["5h", "gemini5h"]]],
    ["Kiro", [["Credit", "kiroCredit"]]],
    ["Muse", [["Weekly", "museWeekly"], ["5h", "muse5h"]]],
  ];
  const selected = (items: [string, PieChartID][]) => items.filter(([, id]) => props.selection().includes(id));
  const usage = (id: PieChartID) => {
    if (isCreditChart(id)) {
      const credits = rateLimitCreditsFor(id, props.response()).credits;
      return credits == null ? "unavailable" : formatCredits(credits);
    }
    const window = rateLimitWindowFor(id, props.response()).window;
    return window == null ? "unavailable" : `${window.usedPercent.toLocaleString(undefined, { maximumFractionDigits: 1 })}% used`;
  };
  return <Show when={props.selection().some((id) => id !== "budget")}>
    <div class="rate-limit-panel">
      <Show when={!props.error} fallback={<p>Rate limits unavailable. Retrying automatically.</p>}>
        <For each={providers}>{([name, items]) =>
          <Show when={selected(items).length > 0}>
            <div class="rate-limit-provider-line">
              <strong class="rate-limit-provider-name">{name}</strong>
              <div class="rate-limit-windows"><For each={selected(items)}>{([label, id]) => {
                const data = () => rateLimitWindowFor(id, props.response());
                const resetsAt = () => data().window?.resetsAt ?? (isCreditChart(id) ? rateLimitCreditsFor(id, props.response()).credits?.resetsAt : undefined);
                return <span class="rate-limit-window">
                  <span>{label} {usage(id)}</span>
                  <Show when={resetsAt()}><span class="rate-limit-reset">{formatResetCompact(resetsAt(), now())}</span></Show>
                  <Show when={rateLimitStatusLabel(data().provider, now())}><span class="rate-limit-status">{rateLimitStatusLabel(data().provider, now())}</span></Show>
                </span>;
              }}</For></div>
            </div>
          </Show>
        }</For>
      </Show>
    </div>
  </Show>;
}
