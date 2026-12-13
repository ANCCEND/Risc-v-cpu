"""Board-level Minesweeper test. Pass an optional pipelined-cpu source directory."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile

project = Path(__file__).resolve().parents[1]
source = Path(sys.argv[1]).resolve() if len(sys.argv)>1 else project
work = Path(tempfile.mkdtemp(prefix="saolei_",dir=os.getenv("CPU21_WORK")))
print("Inputs:", source, "Outputs:", work, flush=True)
for folder in ("rtl", "board"):
    shutil.copytree(source/"srcs"/folder,work/folder)
shutil.copyfile(project/"srcs/tb/tb_saolei.v",work/"tb_saolei.v")
(work/"run.tcl").write_text("run all\nquit\n")
def run(tool,*args):
    exe = shutil.which(tool+".bat") or str(Path(os.getenv("XILINX_VIVADO","D:/xlinx/Vivado/2020.2"))/"bin"/(tool+".bat"))
    log=work/(tool+"_output.txt")
    with log.open("wb") as out:
        result=subprocess.run([exe,*args],cwd=work,stdout=out,stderr=subprocess.STDOUT,timeout=600)
    data=log.read_bytes().decode("utf8","replace")
    if result.returncode or "ERROR:" in data or "FAIL" in data:
        raise SystemExit(data[-1600:])
    return data

rtl=sorted(str(f.relative_to(work)) for f in (work/"rtl").glob("*.v"))
run("xvlog","-d","SAOLEI_ROM","-i","board","-i","rtl",*rtl,"board/cpu21_board_top.v","tb_saolei.v")
run("xelab","tb_saolei","-snapshot","game")
log=run("xsim","game","-tclbatch","run.tcl")
print(log.split("## run all")[-1].split("$finish")[0])
if "PASS saolei" not in log or log.count("WIN opened=")!=3:
    raise SystemExit("Incomplete game simulation")
for dump in work.glob("fb_*.txt"):
    subprocess.run([sys.executable,str(project.parent/"saolei/tools/fb2png.py"),
                    "--quiet",str(dump),str(dump.with_suffix(".png"))],check=True)
