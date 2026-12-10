#!/usr/bin/env python3
"""离线声纹评测：与 App 相同的 CAM++ 模型 + sherpa-onnx。仅开发用，不进 App。

用法：
  python eval.py sweep  <wav目录>   # 长度余数扫描（issue #4201）
  python eval.py score  <wav目录>   # 冒认/本人分数、EER、阈值
说话人 ID 默认取文件名第一个 `_` / `-` 前缀；目录名结构可设置 `SPK_BY_DIR=1`。
"""
import sys, glob, os, re
import numpy as np, soundfile as sf, sherpa_onnx as so

SR = 16000
MODEL = os.path.join(os.path.dirname(__file__), '../../packages/spb_platform/assets/speaker/campplus-cn.onnx')
_ex = so.SpeakerEmbeddingExtractor(so.SpeakerEmbeddingExtractorConfig(model=MODEL, num_threads=2))


def embed(x):
    s = _ex.create_stream()
    s.accept_waveform(SR, x.astype(np.float32))
    s.input_finished()
    if not _ex.is_ready(s):
        return None
    v = np.array(_ex.compute(s))
    return v / np.linalg.norm(v)


def load(path):
    x, sr = sf.read(path, dtype='float32', always_2d=True)
    x = x[:, 0]
    if sr != SR:  # 线性插值重采样，评测够用
        n = int(len(x) * SR / sr)
        x = np.interp(np.linspace(0, len(x) - 1, n), np.arange(len(x)), x).astype(np.float32)
    return x


def trim(x, frame=320):
    """按 20 ms 帧 RMS 裁首尾静音（相对峰值 -35 dB）。"""
    n = len(x) // frame
    if n == 0:
        return x
    rms = np.sqrt((x[: n * frame].reshape(n, frame) ** 2).mean(1))
    on = np.where(rms > rms.max() * 10 ** (-35 / 20))[0]
    return x[on[0] * frame:(on[-1] + 1) * frame] if len(on) else x


def speakers(root):
    files = sorted(sum((glob.glob(os.path.join(root, f'**/*.{e}'), recursive=True) for e in ('wav', 'flac')), []))
    out = {}
    by_dir = os.environ.get('SPK_BY_DIR') == '1'  # 默认按文件名前缀分人
    for f in files:
        sid = os.path.basename(os.path.dirname(f)) if by_dir else re.split(r'[_\-]', os.path.basename(f))[0]
        out.setdefault(sid, []).append(f)
    return out


def cmd_sweep(root):
    rng = np.random.default_rng(0)
    print('base_s  pad_s  total%2s   cos_zero  cos_noise')
    for sid, fs in list(speakers(root).items())[:4]:
        x = trim(load(fs[0]))[: int(2.2 * SR)]
        ref = embed(x)
        print(f'--- {sid} {os.path.basename(fs[0])} len={len(x)/SR:.2f}s')
        for pad in np.arange(0, 2.41, 0.1):
            p = int(pad * SR)
            z = np.concatenate([x, np.zeros(p, np.float32)])
            nz = np.concatenate([x, (rng.standard_normal(p) * 3e-4).astype(np.float32)])
            tot = len(z) / SR
            print(f'{len(x)/SR:6.2f} {pad:6.2f}   {tot % 2:5.2f}    {ref @ embed(z):7.3f}   {ref @ embed(nz):7.3f}')


def rates(tgt, imp, t):
    return (imp >= t).mean(), (tgt < t).mean()  # FAR, FRR


def report(name, tgt, imp):
    tgt, imp = np.array(tgt), np.array(imp)
    ts = np.linspace(-0.2, 1, 1201)
    far = np.array([(imp >= t).mean() for t in ts])
    frr = np.array([(tgt < t).mean() for t in ts])
    i = np.argmin(np.abs(far - frr))
    t_far1 = ts[np.argmax(far <= 0.01)]
    t_frr3 = ts[np.where(frr <= 0.03)[0][-1]] if (frr <= 0.03).any() else float('nan')
    f45, r45 = rates(tgt, imp, 0.45)
    print(f'[{name}] target n={len(tgt)} mean={tgt.mean():.3f}±{tgt.std():.3f} | impostor n={len(imp)} mean={imp.mean():.3f}±{imp.std():.3f}')
    print(f'   EER={(far[i]+frr[i])/2*100:.2f}% @ {ts[i]:.3f} | FAR≤1% → t={t_far1:.3f} (FRR={(tgt < t_far1).mean()*100:.1f}%)'
          f' | FRR≤3% → t={t_frr3:.3f} (FAR={(imp >= t_frr3).mean()*100:.1f}%) | @0.45 FAR={f45*100:.1f}% FRR={r45*100:.1f}%')


def cmd_score(root, n_enroll=3):
    spk = speakers(root)
    for seg in (1.0, 3.0):
        L = int(seg * SR)
        segs = {}
        for sid, fs in spk.items():
            chunks = []
            cap = int(os.environ.get('MAX_SEG', '0')) or 10**9
            for f in fs:
                if len(chunks) >= cap:
                    break
                x = trim(load(f))
                remaining = cap - len(chunks)
                chunks += [
                    x[i:i + L]
                    for i in range(0, len(x) - L + 1, L)
                ][:remaining]
            vs = [v for v in map(embed, chunks) if v is not None]
            if len(vs) > n_enroll:
                segs[sid] = vs
        refs = {}
        for sid, vs in segs.items():
            r = np.mean(vs[:n_enroll], 0)
            refs[sid] = r / np.linalg.norm(r)
        tgt, imp = [], []
        for sid, vs in segs.items():
            for v in vs[n_enroll:]:
                for rid, r in refs.items():
                    (tgt if rid == sid else imp).append(float(r @ v))
        if not tgt or not imp:
            print(f'[{seg}s] 数据不足（说话人 {len(segs)}）')
            continue
        report(f'{seg:.0f}s 段, {len(segs)} 人, 参考={n_enroll} 段平均', tgt, imp)


if __name__ == '__main__':
    {'sweep': cmd_sweep, 'score': cmd_score}[sys.argv[1]](sys.argv[2])
