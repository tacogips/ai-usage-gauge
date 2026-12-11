import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import type { ProviderRateLimits, RateLimitsResponse, RateLimitWindow } from "../src/api";
import { creditFraction, formatCredits, formatResetCompact, formatResetIn, isCreditChart, normalizeHiddenPieRatios, normalizePieCharts, pieFraction, rateLimitCreditsFor, rateLimitStatusLabel, rateLimitWindowFor, toggleHiddenPieRatio, togglePieChart } from "../src/rateLimits";
const window: RateLimitWindow = { kind: "weekly", windowSeconds: 604800, usedPercent: 47, remainingPercent: 53 };
const provider: ProviderRateLimits = { provider: "codex", status: "ok", stale: false, weekly: window, otherWindows: [] };
const sample: RateLimitsResponse = { generatedAt: "2026-10-31T12:00:00Z", scope: "local", providers: [provider] };
const now = new Date("2026-10-31T12:00:00Z");
describe("rate limits", () => {
  test("normalizes and toggles selections", () => {
    expect(normalizePieCharts(undefined)).toEqual(["budget"]);
    expect(normalizePieCharts(["codexWeekly", "x", "claude5h", "claude5h"])).toEqual(["claude5h", "codexWeekly"]);
    expect(normalizePieCharts([])).toEqual(["budget"]);
    expect(togglePieChart("budget", ["budget"])).toEqual(["budget"]);
    expect(togglePieChart("codex5h", ["budget"])).toEqual(["budget", "codex5h"]);
  });
  test("normalizes and toggles hidden pie ratios", () => {
    expect(normalizeHiddenPieRatios(undefined)).toEqual([]);
    expect(normalizeHiddenPieRatios([])).toEqual([]);
    expect(normalizeHiddenPieRatios(["codexWeekly", "x", "budget", "budget"])).toEqual(["budget", "codexWeekly"]);
    expect(normalizeHiddenPieRatios("budget")).toEqual([]);
    expect(toggleHiddenPieRatio("budget", [])).toEqual(["budget"]);
    expect(toggleHiddenPieRatio("budget", ["budget"])).toEqual([]);
    expect(toggleHiddenPieRatio("claude5h", ["codexWeekly"])).toEqual(["claude5h", "codexWeekly"]);
  });
  test("maps windows and clamps fractions", () => {
    expect(rateLimitWindowFor("codexWeekly", sample).window).toEqual(window);
    expect(rateLimitWindowFor("codexWeekly", { ...sample, providers: [{ ...provider, weekly: null }] }).window).toBeNull();
    expect(pieFraction({ ...window, usedPercent: 120 })).toBe(1);
    expect(pieFraction(window)).toBe(0.47);
  });
  test("maps and formats credits", () => {
    const credits = { unit: "credits" as const, enabled: true, unlimited: false, balance: 62500 };
    const withCredits = { ...sample, providers: [{ ...provider, credits }] };
    expect(normalizePieCharts(["codexCredit", "claudeCredit"])).toEqual(["claudeCredit", "codexCredit"]);
    expect(rateLimitCreditsFor("codexCredit", withCredits).credits).toEqual(credits);
    expect(rateLimitCreditsFor("codexWeekly", withCredits).credits).toBeUndefined();
    expect(rateLimitWindowFor("codexCredit", withCredits).window).toBeUndefined();
    expect(formatCredits(credits)).toBe("62,500 credits left");
    expect(formatCredits({ ...credits, unlimited: true })).toBe("unlimited");
    expect(formatCredits({ ...credits, enabled: false })).toBe("no credits");
    expect(formatCredits({ unit: "usd", enabled: false, unlimited: false })).toBe("not enabled");
    expect(formatCredits({ unit: "usd", enabled: true, unlimited: false, used: 12.34, limit: 50, usedPercent: 24.68 })).toBe("$12.34 / $50 used (25%)");
    expect(formatCredits({ unit: "usd", enabled: true, unlimited: false, used: 3 })).toBe("$3 used");
    expect(formatCredits({ unit: "usd", enabled: true, unlimited: false, usedPercent: 10 })).toBe("10% used");
    expect(creditFraction({ unit: "usd", enabled: true, unlimited: false, usedPercent: 140 })).toBe(1);
    expect(creditFraction(credits)).toBeUndefined();
  });
  test("maps Kiro credits and formats usage", () => {
    const credits = { unit: "credits" as const, enabled: true, unlimited: false, used: 0.25, limit: 1928, balance: 1927.75, usedPercent: 0, resetsAt: "2027-01-01T00:00:00Z" };
    const kiro: ProviderRateLimits = { provider: "kiro", status: "ok", stale: false, otherWindows: [], credits };
    const response = { ...sample, providers: [kiro] };
    expect(normalizePieCharts(["kiroCredit", "claude5h", "kiroCredit"])).toEqual(["claude5h", "kiroCredit"]);
    expect(isCreditChart("kiroCredit")).toBe(true);
    expect(rateLimitCreditsFor("kiroCredit", response)).toEqual({ provider: kiro, credits });
    expect(formatCredits(credits)).toBe("0.25 / 1,928 credits (0%)");
    const used = { ...credits, used: 500, balance: 1428, usedPercent: 25.93 };
    expect(formatCredits(used)).toBe("500 / 1,928 credits (26%)");
    expect(creditFraction(used)).toBe(0.2593);
    expect(formatResetCompact(credits.resetsAt, now)).toBe("reset in 61d");
  });
  test("maps Muse windows and normalizes selections", () => {
    const muse5h: RateLimitWindow = { kind: "fiveHour", windowSeconds: 18000, usedPercent: 18, remainingPercent: 82 };
    const museWeekly: RateLimitWindow = { kind: "weekly", windowSeconds: 604800, usedPercent: 44, remainingPercent: 56 };
    const muse: ProviderRateLimits = { provider: "muse", status: "ok", stale: false, fiveHour: muse5h, weekly: museWeekly, otherWindows: [] };
    const response = { ...sample, providers: [muse] };
    expect(normalizePieCharts(["museWeekly", "muse5h", "claude5h"])).toEqual(["claude5h", "muse5h", "museWeekly"]);
    expect(rateLimitWindowFor("muse5h", response).window).toEqual(muse5h);
    expect(rateLimitWindowFor("museWeekly", response).window).toEqual(museWeekly);
    expect(isCreditChart("muse5h")).toBe(false);
  });
  test("formats reset times", () => {
    expect(formatResetIn("2026-10-31T14:13:00Z", now)).toBe("resets in 2h 13m");
    expect(formatResetIn("2026-11-03T16:00:00Z", now)).toBe("resets in 3d 4h");
    expect(formatResetIn(null, now)).toBe("reset time unknown");
    expect(formatResetIn("bad", now)).toBe("reset time unknown");
    expect(formatResetIn("2026-10-31T11:59:00Z", now)).toBe("reset due");
  });
  test("uses compact days or hours until reset", () => {
    expect(formatResetCompact("2026-11-03T16:00:00Z", now)).toBe("reset in 3d");
    expect(formatResetCompact("2026-10-31T14:13:00Z", now)).toBe("reset in 2h");
    expect(formatResetCompact("2026-10-31T12:00:01Z", now)).toBe("reset in 1m");
    expect(formatResetCompact("2026-10-31T11:00:00Z", now)).toBe("reset due");
    expect(formatResetCompact("bad", now)).toBe("reset unknown");
  });
  test("labels each status", () => {
    expect(rateLimitStatusLabel(provider, now)).toBe("");
    expect(rateLimitStatusLabel({ ...provider, status: "unauthorized" }, now)).toBe("Sign in again with the CLI");
    expect(rateLimitStatusLabel({ ...provider, status: "unavailable", message: "Unavailable now" }, now)).toBe("Unavailable now");
    expect(rateLimitStatusLabel({ ...provider, status: "stale", fetchedAt: now.toISOString() }, now)).toBe(`as of ${now.toLocaleString()}`);
  });
  test("shields resource from dashboard failure state", () => {
    const source = readFileSync(new URL("../src/App.tsx", import.meta.url), "utf8");
    expect(source).toContain("shieldResource(rateLimitsResource)");
    expect(source).not.toContain("rateLimitsResource(");
    for (const marker of ["dashboardErrorMessage(", "hasFailedRequest:", "isFetching:"]) {
      const line = source.split("\n").find((item) => item.includes(marker));
      expect(line).toBeDefined();
      expect(line).not.toContain("rateLimits");
    }
  });
});
