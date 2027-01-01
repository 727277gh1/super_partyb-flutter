#!/usr/bin/env python3
"""降噪对 ASR 的影响（中文）：以干净音频的转写为伪参照计算 CER。

用途：验证「降噪应放在 ASR 分支而不是声纹分支」这一设计。声纹分支继续用原始
PCM（见 speaker-verification-evaluation.md 的 GTCRN 结论），本脚本只回答
「同一段带噪音频，过 / 不过 GTCRN，转写质量差多少」。

做法：对同一批 3D-Speaker 音频，先转写干净版本作为参照文本，再在若干退化条件下
（干净、加噪 10/5 dB，各自叠加 GTCRN 开/关）分别转写，计算字符错误率 CER。
参照文本来自 ASR 自身，不是人工标注：它衡量的是「相对干净条件的退化」，
不是绝对准确率，也不能跨模型比较。

用法：
  python asr_denoise_eval.py --asr-dir <SenseVoice 目录> \\
      --root /tmp/3dsp/test --info-csv /tmp/3dsp/files/test_utt2info.csv \\
      --denoise /tmp/spk_models/gtcrn_simple.onnx \\
      --noise-dir /tmp/rirs/RIRS_NOISES/pointsource_noises --max-utts 200
"""

import argparse
import csv
import os
import random
import re

import numpy as np
import sherpa_onnx as so

import eval as E

SR = 16000
PUNCT = re.compile(r'[\s，。、！？：；,.!?:;"\'“”‘’（）()\[\]【】…—\-]+')


def normalize(text):
    return PUNCT.sub('', text or '')


def cer(ref, hyp):
    ref, hyp = normalize(ref), normalize(hyp)
    if not ref:
        return 0.0 if not hyp else 1.0
    previous = list(range(len(hyp) + 1))
    for i, rc in enumerate(ref, 1):
        current = [i]
        for j, hc in enumerate(hyp, 1):
            current.append(min(previous[j] + 1, current[j - 1] + 1,
                               previous[j - 1] + (rc != hc)))
        previous = current
    return previous[-1] / len(ref)


def load_recognizer(directory, kind='sensevoice'):
    """kind=sensevoice 对应服务端 partyb-asr 实际使用的模型（cmd/sherpa-asr）。"""
    model = os.path.join(directory, 'model.int8.onnx')
    tokens = os.path.join(directory, 'tokens.txt')
    if kind == 'sensevoice':
        return so.OfflineRecognizer.from_sense_voice(
            model=model, tokens=tokens, num_threads=2,
            use_itn=True, language='zh',
        )
    return so.OfflineRecognizer.from_paraformer(
        paraformer=model, tokens=tokens, num_threads=2,
    )


def transcribe(recognizer, x):
    stream = recognizer.create_stream()
    stream.accept_waveform(SR, x.astype(np.float32))
    recognizer.decode_stream(stream)
    return stream.result.text


def pick_files(root, info_csv, max_utts, seed):
    paths = []
    with open(info_csv, newline='') as handle:
        for row in csv.DictReader(handle):
            path = os.path.join(root, row['Spk-id'], f"{row['Utt-id']}.wav")
            if not os.path.exists(path):
                path = os.path.join(root, 'test', row['Spk-id'], f"{row['Utt-id']}.wav")
            if os.path.exists(path):
                paths.append(path)
    rng = random.Random(seed)
    rng.shuffle(paths)
    return paths[:max_utts] if max_utts else paths


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--asr-dir', required=True, help='ASR 模型目录（model.int8.onnx + tokens.txt）')
    parser.add_argument('--asr-kind', choices=('sensevoice', 'paraformer'), default='sensevoice')
    parser.add_argument('--root', required=True)
    parser.add_argument('--info-csv', required=True)
    parser.add_argument('--denoise', help='GTCRN ONNX；不给则只测不降噪')
    parser.add_argument('--noise-dir', help='噪声 WAV 目录')
    parser.add_argument('--snr-dbs', default='10,5')
    parser.add_argument('--max-utts', type=int, default=200)
    parser.add_argument('--seed', type=int, default=0)
    args = parser.parse_args()

    recognizer = load_recognizer(args.asr_dir, args.asr_kind)
    paths = pick_files(args.root, args.info_csv, args.max_utts, args.seed)
    if not paths:
        raise SystemExit('未找到音频')
    print(f'utterances={len(paths)} denoise={args.denoise or "off"} '
          f'noise_dir={args.noise_dir or "off"}')

    def run(label, snr_db, use_denoise):
        # 条件之间使用同一噪声随机序列，保证差异只来自降噪。
        E._set_degradation(args.noise_dir if snr_db is not None else None,
                           snr_db, None, args.seed)
        if use_denoise:
            E._get_denoiser(args.denoise)
        else:
            E._denoiser['instance'] = None
            E._denoiser['model'] = None
        if snr_db is None:
            # 干净条件不施加退化；显式清空 rng 以免 _degrade 生效。
            E._noise['rng'] = None
        texts = []
        for path in paths:
            x = E.load(path)
            if use_denoise:
                x = E._denoise(x)
            texts.append(transcribe(recognizer, x))
        return texts

    reference = run('clean', None, False)
    print('条件                  CER(相对干净)   平均字数')
    rows = [('干净', None, False)]
    for snr in [float(v) for v in args.snr_dbs.split(',') if v.strip()]:
        rows.append((f'噪声 {snr:g} dB', snr, False))
        if args.denoise:
            rows.append((f'噪声 {snr:g} dB + 降噪', snr, True))
    if args.denoise:
        rows.append(('干净 + 降噪', None, True))
    for label, snr, use_denoise in rows:
        if label == '干净':
            texts = reference
        else:
            texts = run(label, snr, use_denoise)
        scores = [cer(r, h) for r, h in zip(reference, texts)]
        chars = [len(normalize(t)) for t in texts]
        print(f'{label:<20} {np.mean(scores) * 100:8.2f}%      {np.mean(chars):8.1f}')


if __name__ == '__main__':
    main()
