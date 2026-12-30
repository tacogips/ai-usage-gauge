"""Validate each generated graph and exercise a rejected first attempt offline."""
import json
from pathlib import Path
import subprocess
import tempfile
from unittest import mock
import ingest as queue


def check():
    with tempfile.TemporaryDirectory(dir=queue.raven_paths.output_dir()) as tmp:
        root = Path(tmp)
        definitions = root / "workflows"
        reference = queue.prepare_reference(root)
        ref = queue.ROOT / reference
        assert (ref / "crates/ai-usage-app/src/vendor_login.rs").is_file()
        assert (ref / "impl-plans/active").is_dir()
        assert (ref / "design-docs/user-qa").is_dir()
        assert (ref / "frontend/src").is_dir()
        (ref / "obsolete").touch()
        fresh = queue.prepare_reference(root)
        assert not (queue.ROOT / fresh / "obsolete").exists()
        for pkg in queue.JOBS:
            queue.materialize(pkg, definitions, fresh)
            wf = "gauge-" + pkg
            subprocess.run(["riela", "workflow", "validate", wf, "--workflow-definition-dir",
                            str(definitions)], check=True, stdout=subprocess.PIPE)
            base = definitions / wf
            graph = json.loads((base / "workflow.json").read_text())
            nodes = {n["id"]: json.loads((base / n["nodeFile"]).read_text()) for n in graph["nodes"]}
            steps = {s["id"]: s for s in graph["steps"]}
            for role in ("implement", "test"):
                assert nodes[role]["executionBackend"] == "muse-agent"
                assert nodes[role]["agentSandbox"] == "workspace-write"
                assert nodes[role]["effort"] == "high"
            for key, model in {"design": "gpt-6.3-astra", "design-review": "gemini-4-neon",
                               "design-revision": "gemini-4-neon",
                               "implement": "muse-ember-1.1", "test": "muse-ember-1.1",
                               "review": "gemini-4-neon"}.items():
                assert nodes[key]["model"] == model
                prompt = (base / nodes[key]["promptTemplateFile"]).read_text()
                assert fresh + "/" in prompt and "@REFERENCE@/" not in prompt
                assert "cases.tsv" in prompt
                assert "odin/" + pkg in prompt and "PACKAGE" not in prompt
            revision = nodes["design-revision"]
            assert revision["executionBackend"] == "antigravity-agent"
            assert revision["agentSandbox"] == "workspace-write"
            assert revision["effort"] == "medium"
            assert revision["promptTemplateFile"] == "prompts/design-revision.md"
            assert [e["toStepId"] for e in steps["design-revision"]["transitions"]] == ["design-review"]
            assert nodes["verify"]["command"]["arguments"][-1] == pkg
            assert graph["entryStepId"] == "design"
            for node, flag, yes, no in [("verify", "passed", "review", "implement"),
                                         ("review", "approved", "accepted", "implement"),
                                         ("design-review", "approved", "implement", "design-revision")]:
                assert [(e["label"], e["toStepId"]) for e in steps[node]["transitions"]] == [
                    (flag, yes), ("!(" + flag + ")", no)]
            print(wf, "valid")

        # A failed session repeats that same stage. An exit code alone does
        # not advance the queue without an explicit accepted result.
        attempts, entries = [], []
        def fake(args, **kw):
            if args[2] == "run":
                attempts.append(args[3])
                entries.append(args[args.index("--entry-step")+1] if "--entry-step" in args else None)
                ok = len(attempts) > 1
                data = dict(status="completed" if ok else "failed", exitCode=0 if ok else 1,
                            workflowId=args[3], rootOutput=dict(accepted=ok))
                print(json.dumps(dict(type="run_result", result=data)), file=kw["stdout"])
            return subprocess.CompletedProcess(args, 0)
        with mock.patch.object(queue, "ROOT", root), mock.patch.object(queue, "materialize"), mock.patch.object(queue, "prepare_reference", return_value=fresh), \
                mock.patch.object(queue.raven_paths, "output_dir", return_value=root), \
                mock.patch.object(queue.subprocess, "run", fake), mock.patch.object(queue.time, "sleep"):
            try:
                queue.main()
                assert entries == [None] * (1 + len(queue.JOBS))
                attempts.clear()
                entries.clear()
                stage = root / "odin/usage_sources"
                (stage / "proofs").mkdir(parents=True)
                (stage / "proofs/Verified.lean").touch()
                (stage / "design-review.md").write_text("APPROVED\n")
                queue.main(recheck_sources=True)
                assert entries == ["verify"] + [None] * len(queue.JOBS)
            finally:
                queue.os.chdir(Path(__file__).resolve().parents[2])
        order = ["gauge-" + pkg for pkg in queue.JOBS]
        assert attempts == [order[0], *order]


if __name__ == "__main__":
    check()
