"""OSSV-1383: checks 1 to 3 of OSS Verify's binary checks on one riscv64 fuzz target binary and its quiet twin.

A copy of ossv-1337/run_checks.py with one addition: --extra-inputs DIR (repeatable) appends each file of DIR, in name
order, with the driver's header in front, after the inputs that seed_inputs gives. Without it the inputs are exactly
the ones `oss-verify check --checks` gives the target.

Run from the OSS Verify checkout (it imports oss_verify from there):

    uv run python -I <this file> --binary B --quiet Q --work DIR [--image IMAGE] [--project cjson]
        [--target cjson_read_fuzzer] [--extra-inputs DIR ...] [--out results.json]

It calls the functions of src/oss_verify/check_binaries.py that binary_checks() calls, in the same order and with the
same arguments, and copies none of their code:

- the model from the published proofs' release.yaml: model_release.release_model, model_release.fetch,
  syscall_shapes.Model.load, and check_binaries.staleness for binary_isa and syscall_shapes;
- check 1: check_binaries.elf_check (under guarded, as binary_checks runs it);
- the runs: a job folder laid out as binary_checks lays it out (job/binary, job/quiet, job/inputs/<n>, job/runs with
  "l<n> binary inputs/<n> <target>" and "q<n> quiet inputs/<n> <target>"), run by check_binaries.run_job in a
  container of the toolchain image with the qemu-riscv64-static that check_checks.qemu finds, within
  check_binaries.BUDGET_MINUTES;
- check 2: check_binaries.system_calls with the version text of check_binaries.qemu_version; check 3:
  check_binaries.quiet_loud with check_binaries.whole_runs of check 2's result;
- the inputs: check_binaries.seed_inputs(<checkout>/projects/<project>, <target>).

It prints the model's name and commit from release.yaml, the qemu version, and the three results.
"""
import argparse
import json
import os
import pathlib
import shutil
import sys
import time

from oss_verify import binary_isa
from oss_verify import check_binaries
from oss_verify import check_build
from oss_verify import check_checks
from oss_verify import model_release
from oss_verify import syscall_shapes
from oss_verify.check_build import Failed

DEFAULT_IMAGE = "oss-verify-base-builder:183594e90324a03e-6a6b4816865c"


def load_model():
    """As binary_checks: (release or None, model or the reason it could not be read, isa_stale, shape_stale)."""
    release, root, model = None, None, "the model's version could not be read"
    try:
        release = model_release.release_model()
        root = model_release.fetch(release["repository"], release["commit"])
        model = syscall_shapes.Model.load(root)
    except (Failed, OSError, ValueError) as failure:
        model = f"the model could not be read: {failure}"
    unknown = "the release's model could not be read, so which model the rules match is not known"
    isa_stale = check_binaries.staleness(root, binary_isa, release) if root is not None else unknown
    shape_stale = check_binaries.staleness(root, syscall_shapes, release) if root is not None else unknown
    return release, model, isa_stale, shape_stale


def lay_out_job(job_dir, binary, quiet, inputs, target):
    """The job folder, as binary_checks lays it out for one (target, build)."""
    files = job_dir / "job"
    (files / "inputs").mkdir(parents=True)
    shutil.copyfile(binary, files / "binary")
    os.chmod(files / "binary", 0o755)
    runs = []
    for n, (_, data) in enumerate(inputs):
        (files / "inputs" / str(n)).write_bytes(data)
        runs.append(f"l{n} binary inputs/{n} {target}")
    if quiet is not None:
        shutil.copyfile(quiet, files / "quiet")
        os.chmod(files / "quiet", 0o755)
        runs += [f"q{n} quiet inputs/{n} {target}" for n in range(len(inputs))]
    (files / "runs").write_text("".join(f"{run}\n" for run in runs), encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--binary", required=True, type=pathlib.Path)
    parser.add_argument("--quiet", type=pathlib.Path, help="the quiet twin (omit: check 3 is not-run)")
    parser.add_argument("--work", required=True, type=pathlib.Path, help="a new or empty directory for the job")
    parser.add_argument("--image", default=DEFAULT_IMAGE, help="the OSS Verify toolchain image the runs use")
    parser.add_argument("--project", default="cjson")
    parser.add_argument("--target", default="cjson_read_fuzzer")
    parser.add_argument("--extra-inputs", type=pathlib.Path, action="append", default=[],
                        help="a directory whose files are run too, after the seed inputs (repeatable)")
    parser.add_argument("--out", type=pathlib.Path, help="also write the results as JSON here")
    options = parser.parse_args()

    binary = options.binary.resolve()
    quiet = options.quiet.resolve() if options.quiet else None
    work = options.work.resolve()
    labels = check_build.work_label(work)
    check_build.empty_directory(work, options.image, labels=labels)

    release, model, isa_stale, shape_stale = load_model()
    if release is not None:
        print(f"model: {release['name']} at {release['commit']} (release {release['release']}, from "
              f"{release['from']})", flush=True)
    else:
        print(f"model: {model}", flush=True)
    print(f"MODEL_COMMIT of syscall_shapes: {syscall_shapes.MODEL_COMMIT}", flush=True)
    print(f"stale (binary_isa): {isa_stale or '(not stale)'}", flush=True)
    print(f"stale (syscall_shapes): {shape_stale or '(not stale)'}", flush=True)

    inputs = check_binaries.seed_inputs(check_build.ROOT / "projects" / options.project, options.target)
    seeded = len(inputs)
    for directory in options.extra_inputs:
        for path in sorted(directory.iterdir()):
            if path.is_file():
                inputs.append((f"extra:{path.name}", check_binaries.HEADER + path.read_bytes()))
    if options.extra_inputs:
        print(f"inputs of seed_inputs: {seeded}; extra inputs: {len(inputs) - seeded}", flush=True)
    print(f"inputs ({len(inputs)}): {', '.join(name for name, _ in inputs)}", flush=True)

    job_dir = work / f"{options.target}.filc"
    lay_out_job(job_dir, binary, quiet, inputs, options.target)

    version, results, failure = "", None, None
    deadline = time.monotonic() + check_binaries.BUDGET_MINUTES * 60
    try:
        qemu = check_checks.qemu()
        version = check_binaries.qemu_version(qemu)
        print(f"qemu: {qemu}: {version}", flush=True)
        results = check_binaries.run_job(job_dir, options.image, qemu, labels, deadline - time.monotonic())
    except Failed as error:
        failure = str(error)

    elf = check_binaries.guarded(check_binaries.elf_check, binary, isa_stale)
    if results is not None:
        why_none = "no quiet twin was given"
        calls = check_binaries.guarded(check_binaries.system_calls, model, shape_stale, version, binary, inputs,
                                       results)
        agreement = check_binaries.guarded(check_binaries.quiet_loud, quiet is not None, why_none, inputs, results,
                                           *check_binaries.whole_runs(calls))
    else:
        calls = {"result": "error", "detail": failure or "not run"}
        agreement = {"result": "error", "detail": failure or "not run"}

    block = {"model": release or {"error": model}, "qemu": version, "binary": str(binary),
             "quiet": str(quiet) if quiet else None, "image": options.image,
             "inputs": [name for name, _ in inputs],
             "elf": elf, "system_calls": calls, "quiet_loud": agreement}
    for key, title in (("elf", "check 1 (elf_check)"), ("system_calls", "check 2 (system_calls)"),
                       ("quiet_loud", "check 3 (quiet_loud)")):
        print(f"{title}: {block[key]['result']}: {block[key].get('detail', '')}", flush=True)
    if options.out:
        options.out.write_text(json.dumps(block, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
