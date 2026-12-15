"""Stage FPGA sources for Vivado in an isolated ASCII-only build folder."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
SRCS = HERE.parents[1] / "pipelined-cpu" / "srcs"


def tool(name):
    home = Path(os.getenv("XILINX_VIVADO", "D:/xlinx/Vivado/2020.2"))
    name = name + ".bat" if os.name == "nt" else name
    return shutil.which(name) or str(home / "bin" / name)


def run(work, name, *args):
    with (work / f"{name}.txt").open("wb") as f:
        proc = subprocess.run([tool(name), *args], cwd=work, stdout=f, stderr=subprocess.STDOUT)
    log = (work / f"{name}.txt").read_bytes().decode("utf8", "replace")
    if proc.returncode or "ERROR:" in log or "FAIL " in log:
        raise RuntimeError(f"{name} failed in {work}\n{log[-2400:]}")
    return log


def stage(work):
    print(f"Work directory: {work}", flush=True)
    if not str(work).isascii():
        raise ValueError("Use a new ASCII-only path for --work")
    work.mkdir(parents=True, exist_ok=False)
    for folder in ("board", "rtl"):
        shutil.copytree(SRCS / folder, work / folder)
    for f in (SRCS / "pixel").glob("*.mem"):
        shutil.copy2(f, work)
    shutil.copy2(SRCS / "constrs/cpu21_board_top.xdc", work)
    shutil.copy2(HERE / "implement.tcl", work)
    shutil.copy2(HERE / "lab.tcl", work)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("action", choices=["build", "sim", "victory", "hud", "netlist", "mouse", "mouse-netlist", "sound"])
    p.add_argument("--vio", action="store_true", help="add lab-only VIO button/test probes")
    p.add_argument("--work", type=Path, help="new directory, plain ASCII path")
    args = p.parse_args()
    work = args.work.resolve() if args.work else Path(tempfile.mkdtemp(prefix="fpga_")) / args.action
    stage(work)
    if args.action == "build":
        log = run(
            work,
            "vivado",
            "-mode",
            "batch",
            "-nojournal",
            "-source",
            "implement.tcl",
            "-tclargs",
            "vio" if args.vio else "plain",
        )
        if "PASS_PIXEL_BUILD" not in log or not (work / "saolei.bit").is_file():
            raise RuntimeError("No verified bitstream")
        for line in log.splitlines():
            if line.startswith(("PIXEL_TIMING ", "PASS_PIXEL_BUILD ")):
                print(line)
    elif args.action == "sound":
        benches = ["tb_bgm", "tb_game_sound", "tb_audio_mmio", "tb_saolei_audio"]
        for name in benches:
            shutil.copy2(SRCS / "tb" / (name + ".v"), work)
        rtl = sorted("rtl/" + f.name for f in (work / "rtl").glob("*.v"))
        run(work, "xvlog", "-d", "SAOLEI_ROM", "-d", "SAOLEI_PIXEL",
            "-i", "board", "-i", "rtl", *rtl, "board/cpu21_board_top.v",
            *(name + ".v" for name in benches))
        (work / "run.tcl").write_text("run all\nquit\n", encoding="ascii")
        for name in benches:
            run(work, "xelab", "-top", name, "-snapshot", name)
            log = run(work, "xsim", name, "-tclbatch", "run.tcl")
            (work / (name + ".log")).write_text(log, encoding="utf8")
            if "PASS " not in log:
                raise RuntimeError(log[-1600:])
            if name == "tb_bgm":
                import sys
                sys.path.insert(0, str(HERE.parent / "audio"))
                from bgm import check_capture
                check_capture(work)
            print("\n".join(line for line in log.splitlines() if line.startswith("PASS ")))
    elif args.action == "mouse":
        shutil.copy2(SRCS / "tb/tb_saolei_mouse.v", work)
        rtl = sorted("rtl/" + f.name for f in (work / "rtl").glob("*.v"))
        run(work, "xvlog", "-d", "SAOLEI_ROM", "-d", "SAOLEI_PIXEL",
            "-d", "CHECK_MOUSE_SPEED", "-i", "board", "-i", "rtl", *rtl,
            "board/cpu21_board_top.v", "tb_saolei_mouse.v")
        run(work, "xelab", "-top", "tb_saolei_mouse", "-snapshot", "speed")
        (work / "run.tcl").write_text("run all\nquit\n", encoding="ascii")
        log = run(work, "xsim", "speed", "-tclbatch", "run.tcl")
        if ("PASS mouse speed regression" not in log or log.count("PASS speed SW5_SW4") != 4
                or "PASS mouse button regression" not in log or "BRIDGE_ERROR" in log):
            raise RuntimeError(log[-1600:])
        print("\n".join(line for line in log.splitlines() if line.startswith("PASS ")))
    elif args.action in ("netlist", "mouse-netlist"):
        mouse = args.action == "mouse-netlist"
        module = "cpu21_mouse_scale" if mouse else "cpu21_pixel_state"
        bench = "tb_mouse_scale" if mouse else "tb_pixel_decimal"
        shutil.copy2(SRCS / "tb" / (bench + ".v"), work)
        (work / "synth.tcl").write_text(
            f"read_verilog rtl/{module}.v\n"
            f"synth_design -top {module} -verilog_define SAOLEI_PIXEL "
            "-part xc7a100tcsg324-1 -mode out_of_context\n"
            f"write_verilog -mode funcsim -force {module}_net.v\nexit\n",
            encoding="ascii",
        )
        run(work, "vivado", "-mode", "batch", "-nojournal", "-source", "synth.tcl")
        run(work, "xvlog", module + "_net.v", bench + ".v")
        run(
            work,
            "xelab",
            "-L",
            "unisims_ver",
            "-L",
            "secureip",
            "-top",
            bench,
            "-top",
            "glbl",
            "-snapshot",
            bench,
        )
        (work / "run.tcl").write_text("run all\nquit\n", encoding="ascii")
        log = run(work, "xsim", bench, "-tclbatch", "run.tcl")
        marker = "PASS mouse netlist vectors=84992" if mouse else "PASS netlist"
        if marker not in log:
            raise RuntimeError("Netlist verification incomplete")
        print(marker)
    elif args.action == "hud":
        shutil.copy2(SRCS / "tb/tb_pixel_state.v", work)
        run(work, "xvlog", "-d", "SAOLEI_PIXEL", "rtl/cpu21_pixel_state.v", "tb_pixel_state.v")
        run(work, "xelab", "-top", "tb_pixel_state", "-snapshot", "hud")
        (work / "run.tcl").write_text("run all\nquit\n", encoding="ascii")
        log = run(work, "xsim", "hud", "-tclbatch", "run.tcl")
        if "PASS HUD" not in log:
            raise RuntimeError("HUD regression incomplete")
        print("PASS HUD")
    else:
        from verify_video import simulate

        simulate(work, SRCS, run, victory=args.action == "victory")


if __name__ == "__main__":
    main()
