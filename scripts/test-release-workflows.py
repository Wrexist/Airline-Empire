#!/usr/bin/env python3
"""Keep TestFlight's validation and immutable checkout contract intact."""
from pathlib import Path
import importlib.util
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]


def workflow(name):
    # BaseLoader preserves GitHub's `on` key and expression strings.
    return yaml.load((ROOT / f".github/workflows/{name}.yml").read_text(encoding="utf-8"),
                     Loader=yaml.BaseLoader)


class ReleaseWorkflowTests(unittest.TestCase):
    def test_focused_briefing_success_cannot_authorize_upload(self):
        spec = importlib.util.spec_from_file_location("release_evidence", ROOT / "scripts/check-release-evidence.py")
        evidence = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(evidence)
        focused = [{"name": "iOS app (xcodebuild) · briefing", "conclusion": "success",
                    "steps": [{"name": "Run the UI tests", "conclusion": "success"}]},
                   {"name": "iPad shell (regular width)", "conclusion": "success"}]
        self.assertFalse(evidence.has_full_device_evidence(focused))

    def test_archive_cannot_run_before_all_gates_succeed(self):
        jobs = workflow("ios-testflight")["jobs"]
        self.assertEqual(set(jobs["archive"]["needs"]),
                         {"preflight", "full-validation", "launch-validation"})
        for name in ("archive", "full-validation", "launch-validation"):
            self.assertNotIn("if", jobs[name], "Default success gating must not be bypassed")
            self.assertNotIn("continue-on-error", jobs[name])

    def test_release_explicitly_requests_full_iphone_and_ipad(self):
        job = workflow("ios-testflight")["jobs"]["full-validation"]
        self.assertEqual(job["uses"], "./.github/workflows/ci.yml")
        self.assertEqual(job["with"]["suite"], "full")
        self.assertEqual(job["with"]["ipad"], "true")

    def test_validation_and_archive_share_the_preflight_candidate(self):
        jobs = workflow("ios-testflight")["jobs"]
        expected = "${{ needs.preflight.outputs.candidate-sha }}"
        for name in ("full-validation", "launch-validation"):
            self.assertEqual(jobs[name]["needs"], "preflight")
            self.assertEqual(jobs[name]["with"]["candidate_sha"], expected)
        checkout = next(s for s in jobs["archive"]["steps"]
                        if s.get("uses", "").startswith("actions/checkout@"))
        self.assertEqual(checkout["with"]["ref"], expected)
        self.assertEqual(jobs["launch-validation"]["uses"],
                         "./.github/workflows/launch-safety.yml")

    def test_every_reusable_checkout_uses_the_candidate(self):
        for name in ("ci", "launch-safety"):
            data = workflow(name)
            self.assertEqual(data["on"]["workflow_call"]["inputs"]["candidate_sha"]["required"], "true")
            for job in data["jobs"].values():
                for step in job.get("steps", []):
                    if step.get("uses", "").startswith("actions/checkout@"):
                        self.assertEqual(step["with"]["ref"], "${{ inputs.candidate_sha || github.sha }}")

    def test_reusable_runs_do_not_cancel_their_caller_or_standalone_safety(self):
        groups = [workflow(name)["concurrency"]["group"]
                  for name in ("ci", "launch-safety", "ios-testflight")]
        self.assertEqual(len(set(groups)), 3)
        self.assertIn("github.workflow", groups[1])

    def test_all_five_phone_journeys_remain_in_the_full_matrix(self):
        plan = next(s for s in workflow("ci")["jobs"]["plan"]["steps"]
                    if s.get("name") == "Decide")
        full = plan["run"].split("full)", 1)[1].split(";;", 1)[0]
        for name in ("campaign", "economy", "shell + map", "arrival", "map home"):
            self.assertIn(f'name: "{name}"', full)
        self.assertIn('if [ -n "$CANDIDATE_SHA" ]', plan["run"])
        self.assertIn("inputs.ipad", workflow("ci")["jobs"]["app-ipad"]["if"])

    def test_the_decade_runs_beside_the_suite_and_still_gates_release(self):
        # TD-034: the ten-year world left the Core job for its own, parallel
        # one. It must still be a gate — a release's full-validation calls
        # this workflow, and only an unconditional, failing-closed job blocks
        # the archive — and the suite must not run it a second time.
        jobs = workflow("ci")["jobs"]
        core = next(s for s in jobs["core"]["steps"] if s.get("name") == "Test (debug)")
        self.assertIn('--skip "$DECADE_TEST"', core["run"])
        self.assertEqual(core["env"]["DECADE_TEST"], "tenYearWorldRemainsStableAndContested")
        decade = jobs["core-decade"]
        for key in ("if", "needs", "continue-on-error"):
            self.assertNotIn(key, decade)
        step = next(s for s in decade["steps"] if s.get("name") == "Ten-year world (debug)")
        self.assertEqual(step["env"]["DECADE_TEST"], "tenYearWorldRemainsStableAndContested")
        self.assertIn('swift test --filter "$DECADE_TEST"', step["run"])
        self.assertIn("Test run with 1 test passed", step["run"])
        self.assertNotIn("continue-on-error", step)

    def test_archive_ships_the_toolchain_the_phone_journeys_ran_on(self):
        # iPhone Duo needs the 27.1 SDK; a release that archives with it must
        # have validated with it (docs/IPHONE_DUO.md).
        # 27.1 is the default; 26.6 is the only way back, and it must move
        # validation, StoreKit and the archive together.
        release = workflow("ios-testflight")
        self.assertEqual(release["on"]["workflow_dispatch"]["inputs"]["xcode"]["default"], "27.1")
        jobs = release["jobs"]
        self.assertEqual(jobs["full-validation"]["with"]["xcode"], "${{ inputs.xcode }}")
        self.assertEqual(jobs["launch-validation"]["with"]["xcode"], "${{ inputs.xcode }}")
        self.assertIn("inputs.xcode != '26.6'", jobs["full-validation"]["with"]["duo"])
        fallback = "inputs.xcode == '26.6' && 'macos-26' || 'xcode-27'"
        self.assertIn(fallback, jobs["archive"]["runs-on"])
        ci = workflow("ci")["jobs"]
        self.assertIn(fallback, ci["app"]["runs-on"])
        self.assertIn(fallback, ci["app-ipad"]["runs-on"])
        self.assertIn(fallback, workflow("launch-safety")["jobs"]["app"]["runs-on"])
        self.assertIn("inputs.duo", ci["app-duo"]["if"])

    def test_only_the_hub_review_stays_off_the_release_toolchain(self):
        # Every pinned simulator lane builds with what ships; the hub review
        # alone keeps Xcode 26.2 (its simulated GPU aborts under 26.6).
        for name in ("store-screenshots", "launch-clips", "map-camera-review",
                     "release-performance-review"):
            for job in workflow(name)["jobs"].values():
                self.assertEqual(job["runs-on"], "xcode-27", name)
                self.assertIn("Xcode_27.1.app", job["env"]["DEVELOPER_DIR"], name)
        hub = workflow("hub-view-review")["jobs"]["capture"]
        self.assertEqual(hub["runs-on"], "macos-26")
        self.assertIn("Xcode_26.2.app", hub["env"]["DEVELOPER_DIR"])


if __name__ == "__main__":
    unittest.main()
