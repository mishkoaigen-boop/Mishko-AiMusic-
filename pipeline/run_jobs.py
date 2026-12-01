#!/usr/bin/env python3
"""ينفذ كل ملفات jobs/*.json اللي لسه مالهاش نتيجة في results/.

شكل ملف الشغلانة (jobs/اسم.json):
{
  "url": "لينك الفيديو (درايف بصلاحية أي حد معاه اللينك، أو لينك مباشر)",
  "cut_start": 0,          // ثواني تتشال من الأول
  "cut_end": "auto",       // "auto" = شيل لوجو NotebookLM، أو رقم ثواني، أو 0
  "card": true,            // كارت «إنتاج: Mishko AI Production» في الآخر
  "short": {"start": 0, "len": 59}   // اختياري: نسخة شورت 9:16
}
النتيجة: Release باسم job-<اسم> فيه الفيديو والشورت وصورة المراجعة، وملف results/<اسم>.md.
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
JOBS, RESULTS, WORK = ROOT / "jobs", ROOT / "results", ROOT / "_work"
CLEAN = ROOT / "scripts" / "clean_video.sh"
REPO = os.environ.get("GITHUB_REPOSITORY", "")


def sh(cmd, log):
    log.append("$ " + " ".join(map(str, cmd)))
    r = subprocess.run(list(map(str, cmd)), capture_output=True, text=True)
    out = (r.stdout + r.stderr).strip()
    log.append("\n".join(l for l in out.splitlines() if not l.startswith("frame="))[-3000:])
    if r.returncode != 0:
        raise RuntimeError(f"الأمر فشل ({r.returncode})")
    return r.stdout


def download(url, dest, log):
    if "drive.google.com" in url or "docs.google.com" in url:
        sh(["gdown", "--fuzzy", url, "-O", dest], log)
    else:
        sh(["curl", "-fL", "--retry", "3", "-o", dest, url], log)
    if not dest.exists() or dest.stat().st_size < 10_000:
        raise RuntimeError("الملف اتنزل فاضي أو صغير جدًا. اتأكد إن اللينك متاح لأي حد معاه اللينك.")


def run_job(job_file):
    name = re.sub(r"[^A-Za-z0-9_-]", "-", job_file.stem)
    job = json.loads(job_file.read_text(encoding="utf-8"))
    work = WORK / name
    work.mkdir(parents=True, exist_ok=True)
    log, assets = [], []
    try:
        src = work / "source.mp4"
        download(job["url"], src, log)
        out = work / f"{name}.mp4"
        review = work / f"{name}-review.jpg"
        cmd = [CLEAN, "-i", src, "-o", out, "--review", review,
               "--cut-start", job.get("cut_start", 0),
               "--cut-end", job.get("cut_end", "auto")]
        if not job.get("card", True):
            cmd.append("--no-card")
        short = job.get("short")
        if short:
            sp = work / f"{name}-short.mp4"
            cmd += ["--short", sp, "--short-start", short.get("start", 0),
                    "--short-len", short.get("len", 59)]
            assets.append(sp)
        sh(cmd, log)
        assets = [out] + assets + [review]
        tag = f"job-{name}"
        subprocess.run(["gh", "release", "delete", tag, "-y", "--cleanup-tag"],
                       capture_output=True)
        sh(["gh", "release", "create", tag, *assets, "--title", name,
            "--notes", f"ناتج الشغلانة {job_file.name}"], log)
        status = "✅ تم"
        link = f"https://github.com/{REPO}/releases/tag/{tag}"
    except Exception as e:  # noqa: BLE001
        status, link = f"❌ فشل: {e}", ""
    body = [f"# {name}", "", f"**الحالة:** {status}"]
    if link:
        body += [f"**التحميل:** {link}", "",
                 "الملفات: " + "، ".join(a.name for a in assets)]
    body += ["", "<details><summary>السجل</summary>", "", "```", *log[-40:], "```", "</details>", ""]
    RESULTS.mkdir(exist_ok=True)
    (RESULTS / f"{job_file.stem}.md").write_text("\n".join(body), encoding="utf-8")
    print(status, link)
    return status.startswith("✅")


def main():
    pending = [j for j in sorted(JOBS.glob("*.json"))
               if not (RESULTS / f"{j.stem}.md").exists()]
    if not pending:
        print("مفيش شغلانات جديدة")
        return
    ok = all([run_job(j) for j in pending])
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
