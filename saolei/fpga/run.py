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
    p.add_argument("action", choices=["build", "sim", "victory", "hud", "netlist"])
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
    elif args.action == "netlist":
        shutil.copy2(SRCS / "tb/tb_pixel_decimal.v", work)
        (work / "synth.tcl").write_text(
            "read_verilog rtl/cpu21_pixel_state.v\n"
            "synth_design -top cpu21_pixel_state -verilog_define SAOLEI_PIXEL "
            "-part xc7a100tcsg324-1 -mode out_of_context\n"
            "write_verilog -mode funcsim -force hud_net.v\nexit\n",
            encoding="ascii",
        )
        run(work, "vivado", "-mode", "batch", "-nojournal", "-source", "synth.tcl")
        run(work, "xvlog", "hud_net.v", "tb_pixel_decimal.v")
        run(
            work,
            "xelab",
            "-L",
            "unisims_ver",
            "-L",
            "secureip",
            "-top",
            "tb_pixel_decimal",
            "-top",
            "glbl",
            "-snapshot",
            "decimal",
        )
        (work / "run.tcl").write_text("run all\nquit\n", encoding="ascii")
        log = run(work, "xsim", "decimal", "-tclbatch", "run.tcl")
        if "PASS netlist" not in log:
            raise RuntimeError("Netlist verification incomplete")
        print("PASS netlist")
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
