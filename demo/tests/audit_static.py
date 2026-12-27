#!/usr/bin/env python3

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "app"
KRW = ROOT.parent / "sources" / "krw"


def read(path: Path) -> str:
    return path.read_text(errors="strict")


def main() -> None:
    project = read(ROOT / "Demo.xcodeproj" / "project.pbxproj")
    assert "PRODUCT_BUNDLE_IDENTIFIER = com.forcequit.demo;" in project
    assert "name = Demo;" in project
    assert "DEVELOPMENT_TEAM" not in project
    assert "/Users/" not in project
    assert "../sources/krw" in project
    assert "../sources/kaslr" in project
    assert "kaslr_slide.c in Sources" in project
    assert "grabkernel.m in Sources" in project
    assert (KRW / "krw.m").is_file()

    runner = read(APP / "demo_run.m")
    targets = read(APP / "demo_target.m")
    lease = read(APP / "bulk_session_lease.m")
    for value in (
        "iPhone12,8",
        "24B156",
        "iPhone15,4",
        "iPhone19,2",
        "24A446",
        "iPhone19,4",
        "24A94425",
        "RCDemoTargetPhone15_24A446",
    ):
        assert value in targets
    assert "RCDemoTargetUnsupported" in runner
    assert "krw_duo_remote_call" in runner
    assert "RCDemoTargetPhone15_24A446" in runner
    assert "bulk_session.open" in lease

    duo = read(APP / "remotecall" / "duo_milestone.m")
    worker = read(APP / "remotecall" / "duo_worker_io.m")
    offsets = read(APP / "remotecall" / "offsets_24a94425.h")
    for invariant in (
        "RCPrepareCrossProcessExceptionReply",
        "RCThreadInMachException",
        "no-ptrauth",
        "replaceable_same_boot=1",
        "krw_duo_remote_call",
        "restore=outer-run-loop",
        "24A446 final nested run loop is disabled",
        "KRWDuoRemoteCallTarget24A446Phone15",
        "RCTaskForProc",
        "unavailable-no-ptrauth",
        "RCDuoWorkerIsKernelPointer",
        "RCDuoWorkerCanonicalizePointer",
        "RCFindTROStackSlot",
        "proc.p_proc_ro",
        "proc_ro.pr_task",
    ):
        assert invariant in duo
    for invariant in (
        "RCDuoWorkerIsKernelPointer",
        "RCDuoWorkerCanonicalizePointer",
        "RCIOWorkerFindTROSlot",
        "script_signature=SCAN",
    ):
        assert invariant in worker
    run_start = duo.index("static BOOL RCRunDuoRemoteCall(")
    run_end = duo.index("BOOL krw_duo_remotecall_getpid(")
    run_body = duo[run_start:run_end]
    assert "selfTask = selfProc + o->proc_task" not in run_body
    assert "targetTask = targetProc + o->proc_task" not in run_body
    assert "RCTaskForProc(selfProc, &selfTask" in run_body
    assert "RCTaskForProc(targetProc, &targetTask" in run_body
    assert "localPACAvailable &&" in run_body
    assert "RCPreparePACSigner(selfTask" in run_body
    assert "RC DUO HOST local_pacia=%@" in run_body
    for value in (
        "0xfffffe000b7c8840",
        "0xfffffe000b87f948",
        "\"iPhone15,4\"",
        "KRWDuoRemoteCallTarget24A446Phone15",
        "0xfffffff00af58180",
        "0xfffffff00af97108",
        "offsets.proc_task = 0;",
        "offsets.legacy_va39 = 1;",
        "0x644",
        "0x410",
        "0x42b",
        "0x4e8",
        "0x5d0",
        "0x7d0",
    ):
        assert value in offsets

    print("PASS")


if __name__ == "__main__":
    main()
