#!/usr/bin/env bash
# تنضيف فيديو قبل النشر: قص بداية/نهاية (زي لوجو NotebookLM)، كارت «إنتاج: Mishko AI Production»،
# ضبط الصوت على -14 LUFS، ونسخة شورت 9:16 اختيارية، وصورة مراجعة لمكان القص.
#
# الاستخدام:
#   clean_video.sh -i in.mp4 -o out.mp4 [--cut-start ث] [--cut-end ث|auto] [--no-card]
#                  [--card-sec 4] [--short short.mp4] [--short-start ث] [--short-len 59]
#                  [--font "Noto Kufi Arabic"] [--review review.jpg]
#
# --cut-end auto : يدوّر على آخر تغيير مشهد في آخر 10 ثواني ويقص عنده (لوجو NotebookLM).
# --cut-end 5    : يشيل آخر 5 ثواني بالظبط.
set -euo pipefail

IN=""; OUT=""; CUT_START=0; CUT_END=0; CARD=1; CARD_SEC=4
SHORT=""; SHORT_START=0; SHORT_LEN=59; FONT="${MISHKO_FONT:-Noto Kufi Arabic}"; REVIEW=""
AUTO_WINDOW=10

while [[ $# -gt 0 ]]; do
  case "$1" in
    -i) IN="$2"; shift 2 ;;
    -o) OUT="$2"; shift 2 ;;
    --cut-start) CUT_START="$2"; shift 2 ;;
    --cut-end) CUT_END="$2"; shift 2 ;;
    --no-card) CARD=0; shift ;;
    --card-sec) CARD_SEC="$2"; shift 2 ;;
    --short) SHORT="$2"; shift 2 ;;
    --short-start) SHORT_START="$2"; shift 2 ;;
    --short-len) SHORT_LEN="$2"; shift 2 ;;
    --font) FONT="$2"; shift 2 ;;
    --review) REVIEW="$2"; shift 2 ;;
    *) echo "خيار مش معروف: $1" >&2; exit 1 ;;
  esac
done
[[ -f "$IN" && -n "$OUT" ]] || { sed -n '2,12p' "$0"; exit 1; }

probe() { ffprobe -v error -select_streams "$1" -show_entries "$2" -of csv=p=0 "$IN" | head -1; }
DUR=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$IN")
W=$(probe v:0 stream=width); H=$(probe v:0 stream=height)
FPS=$(probe v:0 stream=r_frame_rate)
HAS_AUDIO=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$IN" | head -1)
# أبعاد زوجية عشان x264
W=$(( W / 2 * 2 )); H=$(( H / 2 * 2 ))

# ---- تحديد نقطة النهاية ----
END_AT="$DUR"
if [[ "$CUT_END" == "auto" ]]; then
  FROM=$(python3 -c "print(max(0, $DUR - $AUTO_WINDOW))")
  LAST=$(ffmpeg -hide_banner -ss "$FROM" -i "$IN" -an \
          -vf "select='gt(scene,0.30)',showinfo" -f null - 2>&1 \
        | grep -o 'pts_time:[0-9.]*' | tail -1 | cut -d: -f2 || true)
  if [[ -n "$LAST" ]]; then
    END_AT=$(python3 -c "print(round($FROM + $LAST - 0.04, 3))")
    echo "قص تلقائي: آخر تغيير مشهد عند $END_AT ث (من $DUR)"
  else
    echo "تحذير: مالقتش تغيير مشهد في آخر $AUTO_WINDOW ث، مش هقص النهاية" >&2
  fi
elif python3 -c "import sys; sys.exit(0 if float('$CUT_END') > 0 else 1)"; then
  END_AT=$(python3 -c "print(round($DUR - $CUT_END, 3))")
fi
KEEP=$(python3 -c "print(round($END_AT - $CUT_START, 3))")

# ---- صورة مراجعة: آخر 6 ثواني قبل القص + أول ما اتشال ----
if [[ -n "$REVIEW" ]]; then
  RS=$(python3 -c "print(max(0, $END_AT - 6))")
  ffmpeg -hide_banner -loglevel error -y -ss "$RS" -i "$IN" -t 9 \
    -vf "fps=1,scale=480:-2,drawtext=text='%{pts\:hms\:${RS}}':x=8:y=8:fontsize=22:fontcolor=yellow:box=1:boxcolor=black@0.6,tile=3x3" \
    -frames:v 1 "$REVIEW"
fi

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
printf 'إنتاج' > "$TMP/l1.txt"
printf 'Mishko AI Production' > "$TMP/l2.txt"

SCALE="scale=${W}:${H}:force_original_aspect_ratio=decrease,pad=${W}:${H}:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=${FPS},format=yuv420p"
if [[ -n "$HAS_AUDIO" ]]; then
  AIN="[0:a]atrim=duration=${KEEP},asetpts=PTS-STARTPTS,aresample=48000,aformat=channel_layouts=stereo[a0]"
else
  AIN="anullsrc=r=48000:cl=stereo,atrim=duration=${KEEP}[a0]"
fi

if [[ "$CARD" == 1 ]]; then
  FS1=$(( H / 16 )); FS2=$(( H / 10 ))
  FOUT=$(python3 -c "print($CARD_SEC - 0.6)")
  CARDV="color=c=0x0b0b0f:s=${W}x${H}:r=${FPS}:d=${CARD_SEC},format=yuv420p,\
drawtext=textfile=$TMP/l1.txt:font='${FONT}':fontcolor=0xd8b26a:fontsize=${FS1}:x=(w-tw)/2:y=h/2-th-${FS1}/2:text_shaping=1,\
drawtext=textfile=$TMP/l2.txt:font='${FONT}':fontcolor=white:fontsize=${FS2}:x=(w-tw)/2:y=h/2+${FS1}/4:text_shaping=1,\
fade=t=in:st=0:d=0.6,fade=t=out:st=${FOUT}:d=0.6,setsar=1[vc]"
  CARDA="anullsrc=r=48000:cl=stereo,atrim=duration=${CARD_SEC}[ac]"
  FC="[0:v]trim=duration=${KEEP},setpts=PTS-STARTPTS,${SCALE}[v0];${AIN};${CARDV};${CARDA};\
[v0][a0][vc][ac]concat=n=2:v=1:a=1[vv][aa];[aa]loudnorm=I=-14:TP=-1.5:LRA=11,aresample=48000[an]"
else
  FC="[0:v]trim=duration=${KEEP},setpts=PTS-STARTPTS,${SCALE}[vv];${AIN};[a0]loudnorm=I=-14:TP=-1.5:LRA=11,aresample=48000[an]"
fi

ffmpeg -hide_banner -loglevel error -stats -y -ss "$CUT_START" -i "$IN" \
  -filter_complex "$FC" -map "[vv]" -map "[an]" \
  -c:v libx264 -preset veryfast -crf 19 -c:a aac -b:a 192k -movflags +faststart "$OUT"
echo "تم: $OUT (المحتوى $KEEP ث + كارت ${CARD_SEC}ث)"

# ---- نسخة شورت 9:16 بخلفية مموهة ----
if [[ -n "$SHORT" ]]; then
  ffmpeg -hide_banner -loglevel error -stats -y -ss "$SHORT_START" -t "$SHORT_LEN" -i "$OUT" \
    -filter_complex "[0:v]split[a][b];[a]scale=1080:1920:force_original_aspect_ratio=increase,crop=1080:1920,boxblur=20:2[bg];\
[b]scale=1080:-2[fg];[bg][fg]overlay=(W-w)/2:(H-h)/2,format=yuv420p[v]" \
    -map "[v]" -map 0:a? -c:v libx264 -preset veryfast -crf 20 -c:a aac -b:a 160k -movflags +faststart "$SHORT"
  echo "تم الشورت: $SHORT"
fi
