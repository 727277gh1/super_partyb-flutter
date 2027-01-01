#!/usr/bin/env python3
"""离线声纹评测（CAM++ / ERes2Net-Base 等 sherpa-onnx 模型通用）。

score 以 20 ms RMS 活动帧近似有声帧，按累计有声时长生成 1 s / 3 s 片段；
enrollment 与 test 按相异会话组隔离。默认适配 LibriSpeech
目录 `<speaker>/<chapter>/<speaker>-<chapter>-<utterance>.flac`，以 chapter 目录作为
会话代理（数据集没有显式录音 session 标签，不能保证跨日/跨设备独立）。RMS 门控不是
神经 VAD，结果仅是开发期对照，不可当作目标设备的 FAR/FRR 保证。

用法：
  python eval.py score <音频目录> [--session-by parent|filename] [--model 模型.onnx]
  python eval.py sweep <音频目录>
  python eval.py selftest
  # 3D-Speaker 测试集：按 Spk-id 分说话人、Seg-id 分会话，可分别限定注册/测试设备
  python eval.py score /tmp/3dsp/test --layout 3dspeaker \
      --info-csv /tmp/3dsp/files/test_utt2info.csv [--device-enroll PC] [--device-test ANDROID,IPHONE]
  # 加噪 / 加混响（RIRS_NOISES），检验阈值在退化条件下的鲁棒性；划分不变
  python eval.py score /tmp/3dsp/test --layout 3dspeaker --info-csv ... \
      --noise-dir /tmp/rirs/RIRS_NOISES/pointsource_noises --snr-db 10 \
      [--reverb-dir /tmp/rirs/RIRS_NOISES/real_rirs_isotropic_noises]

平铺目录可用 `--session-by filename`（每个文件视作独立录音会话）。若一个会话
跨多个目录/文件，应先整理目录，或不要把文件级分组误称为独立会话。
环境变量：SPK_BY_DIR=1 按文件直接父目录取说话人；MAX_SEG=N 限制每个
speaker/session 最多评测片段数（便于快速抽样，不改变会话隔离）；SPK_MODEL 指定模型。
"""

import argparse
import csv
import glob
import os
import re
import tempfile

import numpy as np
import soundfile as sf
import sherpa_onnx as so

SR = 16000
FRAME_SAMPLES = 320  # 20 ms at 16 kHz.
FRAME_SECONDS = FRAME_SAMPLES / SR
MIN_RMS = 0.0005
RELATIVE_RMS = 0.05  # Match the speaker-only trim gate in the app.
MAX_VOICE_GAP_FRAMES = 50  # Do not bridge a pause longer than 1 s.
MODEL = os.environ.get('SPK_MODEL') or os.path.join(
    os.path.dirname(__file__),
    '../../packages/spb_platform/assets/speaker/eres2net-base-cn.onnx',
)
_extractor = None
_extractor_model = None
# 应用当前按有声时长分档的阈值（ERes2Net-Base 标度；<1 s 单边只接受，此处列全便于对照）。
APP_THRESHOLDS = (0.20, 0.25, 0.30, 0.35, 0.40, 0.50)  # 0.20/0.30/0.40 为当前应用档位
# 退化条件（加噪 / 混响）：由命令行设置，load() 对每条音频独立随机施加。
_noise = {'files': None, 'snr_db': None, 'rng': None}
_reverb = {'files': None, 'rng': None}
# 应用层降噪候选（sherpa-onnx OfflineSpeechDenoiser，GTCRN）；None 表示不降噪。
_denoiser = {'instance': None, 'model': None}


def _get_denoiser(model_path):
    if _denoiser['instance'] is None or _denoiser['model'] != model_path:
        config = so.OfflineSpeechDenoiserConfig(
            model=so.OfflineSpeechDenoiserModelConfig(
                gtcrn=so.OfflineSpeechDenoiserGtcrnModelConfig(model=model_path),
                num_threads=1,
            )
        )
        _denoiser['instance'] = so.OfflineSpeechDenoiser(config)
        _denoiser['model'] = model_path
    return _denoiser['instance']


def _denoise(x):
    """GTCRN 降噪：输出长度与输入一致，但整体电平会被重新缩放，所以 RMS 能量闸
    必须继续基于降噪前的原始 PCM（见文档「降噪只放在声纹分支」）。"""
    denoiser = _denoiser['instance']
    y = np.asarray(denoiser.run(x, SR).samples, dtype=np.float32)
    if len(y) < len(x):
        y = np.pad(y, (0, len(x) - len(y)))
    return y[:len(x)]


def _set_degradation(noise_dir=None, snr_db=None, reverb_dir=None, seed=0):
    """snr_db 按「有声帧语音功率 / 噪声功率」计算；混响为与房间脉冲响应卷积后归一。"""
    pattern = os.path.join(noise_dir or '', '**', '*.wav')
    _noise['files'] = sorted(glob.glob(pattern, recursive=True)) if noise_dir else None
    pattern = os.path.join(reverb_dir or '', '**', '*.wav')
    _reverb['files'] = sorted(glob.glob(pattern, recursive=True)) if reverb_dir else None
    _noise['snr_db'] = snr_db
    _noise['rng'] = _reverb['rng'] = np.random.default_rng(seed + 1000)


def _resample(x, rate):
    if rate == SR or not len(x):
        return x
    count = int(len(x) * SR / rate)
    return np.interp(np.linspace(0, len(x) - 1, count), np.arange(len(x)), x).astype(np.float32)


def _degrade(x):
    rng = _noise['rng']
    if _reverb['files']:
        rir, rate = sf.read(str(rng.choice(_reverb['files'])), dtype='float32', always_2d=True)
        rir = _resample(rir[:, 0], rate)
        rir = rir / (np.sqrt(np.sum(rir ** 2)) or 1.0)
        size = 1 << int(np.ceil(np.log2(len(x) + len(rir) - 1)))
        y = np.fft.irfft(np.fft.rfft(x, size) * np.fft.rfft(rir, size), size)[:len(x)]
        x = y.astype(np.float32)
        peak = float(np.abs(x).max())
        if peak > 0.99:
            x = x * (0.99 / peak)
    if _noise['files'] and _noise['snr_db'] is not None:
        noise, rate = sf.read(str(rng.choice(_noise['files'])), dtype='float32', always_2d=True)
        noise = _resample(noise[:, 0], rate)
        if len(noise):
            start = int(rng.integers(len(noise)))
            noise = np.resize(np.roll(noise, -start), len(x))
            frames = x[:len(x) // FRAME_SAMPLES * FRAME_SAMPLES].reshape(-1, FRAME_SAMPLES)
            power = np.mean(frames ** 2, axis=1)
            active = voiced_mask(x)
            speech_power = float(power[active].mean()) if active.any() else float(power.mean() or 0)
            noise_power = float(np.mean(noise ** 2)) or 1e-12
            noise = noise * np.sqrt(speech_power / noise_power / (10 ** (_noise['snr_db'] / 10)))
            x = (x + noise).astype(np.float32)
            peak = float(np.abs(x).max())
            if peak > 0.99:
                x = x * (0.99 / peak)
    return x


def _process(path):
    """读取 → 退化；评测里的所有音频统一走这里。"""
    return load(path)


def _get_extractor():
    global _extractor, _extractor_model
    if _extractor is None or _extractor_model != MODEL:
        config = so.SpeakerEmbeddingExtractorConfig(model=MODEL, num_threads=2)
        _extractor = so.SpeakerEmbeddingExtractor(config)
        _extractor_model = MODEL
    return _extractor


def embed(x):
    extractor = _get_extractor()
    stream = extractor.create_stream()
    stream.accept_waveform(SR, x.astype(np.float32))
    stream.input_finished()
    if not extractor.is_ready(stream):
        return None
    vector = np.asarray(extractor.compute(stream), dtype=np.float64)
    norm = np.linalg.norm(vector)
    if not np.isfinite(norm) or norm <= 0 or not np.isfinite(vector).all():
        return None
    return vector / norm


def load(path):
    x, sample_rate = sf.read(path, dtype='float32', always_2d=True)
    x = x[:, 0]
    if sample_rate != SR:
        count = int(len(x) * SR / sample_rate)
        if count == 0 or len(x) == 0:
            return np.zeros(0, dtype=np.float32)
        x = np.interp(
            np.linspace(0, len(x) - 1, count),
            np.arange(len(x)),
            x,
        ).astype(np.float32)
    if _noise['rng'] is not None:
        x = _degrade(x)
    return x


def voiced_mask(x):
    """RMS activity proxy aligned to app trim; one bool per complete 20 ms frame."""
    frame_count = len(x) // FRAME_SAMPLES
    if frame_count == 0:
        return np.zeros(0, dtype=bool)
    frames = x[:frame_count * FRAME_SAMPLES].reshape(frame_count, FRAME_SAMPLES)
    rms = np.sqrt(np.mean(np.square(frames, dtype=np.float64), axis=1))
    peak = float(rms.max(initial=0.0))
    if peak <= 0:
        return np.zeros(frame_count, dtype=bool)
    threshold = max(MIN_RMS, peak * RELATIVE_RMS)
    return rms > threshold


def trim(x):
    """Remove obvious edge inactivity and retain one 20 ms context frame."""
    active = np.flatnonzero(voiced_mask(x))
    if len(active) == 0:
        return np.zeros(0, dtype=np.float32)
    frame_count = len(x) // FRAME_SAMPLES
    first = max(0, int(active[0]) - 1)
    last = min(frame_count - 1, int(active[-1]) + 1)
    return x[first * FRAME_SAMPLES:(last + 1) * FRAME_SAMPLES]


def voiced_windows(x, target_seconds):
    """Yield PCM windows containing target_seconds of RMS-active frames.

    Internal pauses up to one second remain in the PCM passed to the model; longer gaps
    start a new region. The reported duration counts active frames only, not wall time.
    Windows do not share active frames; a single context frame may overlap at edges.
    """
    active = np.flatnonzero(voiced_mask(x))
    target_frames = int(round(target_seconds / FRAME_SECONDS))
    if target_frames <= 0 or len(active) < target_frames:
        return

    # Keep naturally contiguous speech together, but don't let a long pause inflate
    # a duration bin or dominate the embedding.
    cuts = np.flatnonzero(np.diff(active) > MAX_VOICE_GAP_FRAMES) + 1
    for region in np.split(active, cuts):
        for offset in range(0, len(region) - target_frames + 1, target_frames):
            chosen = region[offset:offset + target_frames]
            first = max(0, int(chosen[0]) - 1)
            last = min(len(x) // FRAME_SAMPLES - 1, int(chosen[-1]) + 1)
            pcm = x[first * FRAME_SAMPLES:(last + 1) * FRAME_SAMPLES]
            yield pcm, len(chosen) * FRAME_SECONDS


def _audio_files(root):
    return sorted(
        path
        for extension in ('wav', 'flac')
        for path in glob.glob(
            os.path.join(root, f'**/*.{extension}'), recursive=True
        )
    )


def speakers(root, *, session_by='parent'):
    """Return speaker -> session -> paths; never silently merge sessions."""
    out = {}
    by_dir = os.environ.get('SPK_BY_DIR') == '1'
    for path in _audio_files(root):
        name = os.path.basename(path)
        sid = os.path.basename(os.path.dirname(path)) if by_dir else re.split(r'[_-]', name)[0]
        if session_by == 'filename':
            session = os.path.splitext(name)[0]
        else:
            session = os.path.relpath(os.path.dirname(path), root)
        out.setdefault(sid, {}).setdefault(session, []).append(path)
    return out


def speakers_3dspeaker(root, info_csv, devices=None):
    """3D-Speaker: speaker = Spk-id, session = Seg-id（同稿同设备的一次录音段落）。

    同一段落会被多台设备同时录下，因此「注册设备 / 测试设备」分开过滤即可得到跨设备
    trial；注册与测试仍排除同一 Seg-id，避免同稿同段的文本相关带来乐观偏差。
    """
    out = {}
    with open(info_csv, newline='') as handle:
        for row in csv.DictReader(handle):
            if devices and row['Device'] not in devices:
                continue
            # test_wav.scp 里的路径相对解压根目录（test/<spk>/<utt>.wav）；
            # root 既可指向解压根目录，也可直接指向 test 目录。
            path = os.path.join(root, row['Spk-id'], f"{row['Utt-id']}.wav")
            if not os.path.exists(path):
                path = os.path.join(root, 'test', row['Spk-id'], f"{row['Utt-id']}.wav")
            if not os.path.exists(path):
                continue
            out.setdefault(row['Spk-id'], {}).setdefault(row['Seg-id'], []).append(path)
    return out


def cmd_sweep(root, **_):
    rng = np.random.default_rng(0)
    print('base_s  pad_s  total%2s   cos_zero  cos_noise')
    for sid, sessions in list(speakers(root).items())[:4]:
        path = next(path for paths in sessions.values() for path in paths)
        x = trim(load(path))[:int(2.2 * SR)]
        reference = embed(x)
        if reference is None:
            continue
        print(f'--- speaker={sid} file={os.path.basename(path)} len={len(x) / SR:.2f}s')
        for pad in np.arange(0, 2.41, 0.1):
            count = int(pad * SR)
            zeros = np.concatenate([x, np.zeros(count, np.float32)])
            noise = np.concatenate([
                x,
                (rng.standard_normal(count) * 3e-4).astype(np.float32),
            ])
            total = len(zeros) / SR
            zero_vector, noise_vector = embed(zeros), embed(noise)
            cz = float(reference @ zero_vector) if zero_vector is not None else float('nan')
            cn = float(reference @ noise_vector) if noise_vector is not None else float('nan')
            print(f'{len(x) / SR:6.2f} {pad:6.2f}   {total % 2:5.2f}    {cz:7.3f}   {cn:7.3f}')


def rates(target, impostor, threshold):
    return float((impostor >= threshold).mean()), float((target < threshold).mean())


def report(name, target, impostor, operating_threshold):
    target, impostor = np.asarray(target), np.asarray(impostor)
    if len(target) == 0 or len(impostor) == 0:
        print(f'[{name}] 无足够的 target/impostor trial')
        return
    thresholds = np.linspace(-0.2, 1.0, 1201)
    far = np.asarray([(impostor >= threshold).mean() for threshold in thresholds])
    frr = np.asarray([(target < threshold).mean() for threshold in thresholds])
    eer_index = int(np.argmin(np.abs(far - frr)))
    far1_indices = np.flatnonzero(far <= 0.01)
    frr3_indices = np.flatnonzero(frr <= 0.03)
    threshold_far1 = thresholds[far1_indices[0]] if len(far1_indices) else float('nan')
    threshold_frr3 = thresholds[frr3_indices[-1]] if len(frr3_indices) else float('nan')
    far_op, frr_op = rates(target, impostor, operating_threshold)
    print(
        '   应用阈值对照：'
        + '；'.join(
            f'@{t:.2f} FAR={rates(target, impostor, t)[0] * 100:.1f}% '
            f'FRR={rates(target, impostor, t)[1] * 100:.1f}%'
            for t in APP_THRESHOLDS
        )
    )
    print(
        f'[{name}] target n={len(target)} mean={target.mean():.3f}±{target.std():.3f} | '
        f'impostor n={len(impostor)} mean={impostor.mean():.3f}±{impostor.std():.3f}'
    )
    print(
        f'   EER={(far[eer_index] + frr[eer_index]) / 2 * 100:.2f}% '
        f'@ {thresholds[eer_index]:.3f} | '
        f'FAR≤1% → t={threshold_far1:.3f} '
        f'(FRR={(target < threshold_far1).mean() * 100:.1f}%) | '
        f'FRR≤3% → t={threshold_frr3:.3f} '
        f'(FAR={(impostor >= threshold_frr3).mean() * 100:.1f}%) | '
        f'@{operating_threshold:.2f} FAR={far_op * 100:.1f}% FRR={frr_op * 100:.1f}%'
    )


def _embed_sessions(grouped, target_seconds, max_segments):
    target = {}
    for sid, sessions in grouped.items():
        target[sid] = {}
        for session, paths in sessions.items():
            vectors = []
            for path in paths:
                # 与客户端一致的顺序：能量判定/裁剪基于原始 PCM，降噪只作用于
                # 裁出的窗口（降噪会整体改写电平，不能拿它来做能量闸）。
                for pcm, _voiced_seconds in voiced_windows(_process(path), target_seconds):
                    if _denoiser['instance'] is not None:
                        pcm = _denoise(pcm)
                    vector = embed(pcm)
                    if vector is not None:
                        vectors.append(vector)
                        if max_segments and len(vectors) >= max_segments:
                            break
                if max_segments and len(vectors) >= max_segments:
                    break
            if vectors:
                target[sid][session] = vectors
    return target


def _partition_sessions(sessions, enroll_session):
    """Return enrollment vectors and held-out session vectors separately."""
    enrollment = sessions.get(enroll_session, [])
    test = {
        session: vectors
        for session, vectors in sessions.items()
        if session != enroll_session
    }
    return enrollment, test


def _device_list(value):
    return {item.strip() for item in value.split(',') if item.strip()} if value else None


def cmd_score(root, *, session_by='parent', max_segments=0, enroll_segments=3, seed=0,
              layout='auto', info_csv=None, device_enroll=None, device_test=None,
              durations=(1.0, 3.0), noise_dir=None, snr_db=None, reverb_dir=None,
              denoise=None, max_speakers=0, **_):
    _set_degradation(noise_dir, snr_db, reverb_dir, seed)
    if denoise:
        _get_denoiser(denoise)
        print(f'denoise: {denoise}')
    if noise_dir or reverb_dir:
        print(f'degradation: snr_db={snr_db} noise={bool(noise_dir)} reverb={bool(reverb_dir)} seed={seed}')
    enroll_grouped = test_grouped = None
    if layout in ('auto', '3dspeaker') and info_csv:
        enroll_grouped = speakers_3dspeaker(root, info_csv, _device_list(device_enroll))
        test_grouped = speakers_3dspeaker(root, info_csv, _device_list(device_test))
        grouped = enroll_grouped
        layout = '3dspeaker'
    else:
        grouped = speakers(root, session_by=session_by)
    if not grouped:
        raise SystemExit(f'未找到 WAV/FLAC 文件：{root}')
    session_counts = [len(sessions) for sessions in grouped.values()]
    print(
        f'data: {len(grouped)} speaker groups, '
        f'{sum(session_counts)} session groups '
        f'({"Seg-id" if layout == "3dspeaker" else "parent-directory proxies"}); '
        f'layout={layout}; session_by={session_by}; '
        f'speaker_by_dir={os.environ.get("SPK_BY_DIR") == "1"}'
    )
    if layout == '3dspeaker':
        print(
            f'enroll devices={sorted(_device_list(device_enroll) or []) or "ALL"}; '
            f'test devices={sorted(_device_list(device_test) or []) or "ALL"}'
        )
    if len(grouped) < 2:
        raise SystemExit('至少需要 2 个说话人才能计算冒认分数。')

    rng = np.random.default_rng(seed)
    # Choose one enrollment session per speaker before duration binning. This keeps
    # the 1 s and 3 s comparisons on the same held-out session split.
    enroll_session_by_speaker = {}
    for sid, sessions in grouped.items():
        names = sorted(sessions)
        if names:
            enroll_session_by_speaker[sid] = names[int(rng.integers(len(names)))]
    same_set = test_grouped is grouped
    if max_speakers and len(grouped) > max_speakers:
        # 确定性子采样：按说话人 id 排序取前 N 个，便于不同条件间对照。
        grouped = {sid: grouped[sid] for sid in sorted(grouped)[:max_speakers]}
        if not same_set:
            test_grouped = {sid: test_grouped[sid] for sid in grouped if sid in test_grouped}
        same_set = test_grouped is grouped
    embedded_enroll = {
        seconds: _embed_sessions(grouped, seconds, max_segments)
        for seconds in durations
    }
    embedded_test = (
        embedded_enroll
        if same_set
        else {
            seconds: _embed_sessions(test_grouped, seconds, max_segments)
            for seconds in durations
        }
    )
    for seconds in durations:
        session_vectors = embedded_enroll[seconds]
        test_vectors = embedded_test[seconds]
        references = {}
        tests = {}
        skipped_sessions = 0
        for sid, sessions in session_vectors.items():
            enroll_session = enroll_session_by_speaker.get(sid)
            if enroll_session is None:
                skipped_sessions += 1
                continue
            enroll, _ = _partition_sessions(sessions, enroll_session)
            _, held_out_sessions = _partition_sessions(
                test_vectors.get(sid, {}), enroll_session
            )
            if len(enroll) < enroll_segments or not any(held_out_sessions.values()):
                skipped_sessions += 1
                continue
            enroll = enroll[:enroll_segments]
            reference = np.mean(enroll, axis=0)
            norm = np.linalg.norm(reference)
            if not np.isfinite(norm) or norm <= 0:
                skipped_sessions += 1
                continue
            references[sid] = reference / norm
            # The held-out test recordings are all from different sessions.
            held_out = [
                vector
                for vectors in held_out_sessions.values()
                for vector in vectors
            ]
            if held_out:
                tests[sid] = (enroll_session, held_out)
            else:
                references.pop(sid, None)
                skipped_sessions += 1

        target_scores, impostor_scores = [], []
        held_out_session_count = 0
        for sid, (enroll_session, vectors) in tests.items():
            held_out_sessions = [
                session for session, values in test_vectors[sid].items()
                if session != enroll_session and values
            ]
            held_out_session_count += len(held_out_sessions)
            reference = references[sid]
            target_scores.extend(float(reference @ vector) for vector in vectors)
            for other_sid, other_reference in references.items():
                if other_sid != sid:
                    impostor_scores.extend(
                        float(other_reference @ vector) for vector in vectors
                    )

        print(
            f'{seconds:.0f}s voiced windows: speakers={len(tests)}, '
            f'enroll_sessions={len(references)}, held_out_sessions={held_out_session_count}, '
            f'skipped_speakers={skipped_sessions}, enroll_segments={enroll_segments}'
        )
        # 应用当前档位阈值（ERes2Net-Base 标度），不是从本评测集挑选的值。
        threshold = 0.40 if seconds < 3 else 0.50
        report(
            f'{seconds:.0f}s voiced duration, disjoint sessions',
            target_scores,
            impostor_scores,
            threshold,
        )


def cmd_selftest(**_):
    # Synthetic PCM verifies duration accounting and grouping without loading CAM++.
    active = np.full(FRAME_SAMPLES, 2000 / 32768, dtype=np.float32)
    silence = np.zeros(FRAME_SAMPLES, dtype=np.float32)
    pcm = np.concatenate([
        np.tile(silence, 3), np.tile(active, 30),
        np.tile(silence, 10), np.tile(active, 20), np.tile(silence, 3),
    ])
    mask = voiced_mask(pcm)
    assert int(mask.sum()) == 50, int(mask.sum())
    one_second = list(voiced_windows(pcm, 1.0))
    assert len(one_second) == 1, len(one_second)
    assert abs(one_second[0][1] - 1.0) < 1e-9, one_second[0][1]
    three_second = list(voiced_windows(pcm, 3.0))
    assert not three_second

    with tempfile.TemporaryDirectory() as root:
        first = os.path.join(root, 'spk1', 'session-a')
        second = os.path.join(root, 'spk1', 'session-b')
        os.makedirs(first)
        os.makedirs(second)
        for directory, name in ((first, '0001'), (second, '0002')):
            sf.write(
                os.path.join(directory, f'spk1-{name}-0000.wav'),
                np.zeros(SR, dtype=np.float32),
                SR,
            )
        grouped = speakers(root)
        assert set(grouped['spk1']) == {'spk1/session-a', 'spk1/session-b'}, grouped
    enroll, test = _partition_sessions(
        {'session-a': ['enroll'], 'session-b': ['test']},
        'session-a',
    )
    assert enroll == ['enroll']
    assert set(test) == {'session-b'}
    assert not set(test).intersection({'session-a'})
    print('selftest passed: voiced-duration windows and disjoint session split')


def main(argv=None):
    global MODEL
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('score', 'sweep', 'selftest'))
    parser.add_argument('root', nargs='?', help='WAV/FLAC 根目录')
    parser.add_argument('--session-by', choices=('parent', 'filename'), default='parent')
    parser.add_argument('--model', default=MODEL, help='sherpa-onnx 说话人 embedding 模型')
    parser.add_argument('--max-segments', type=int, default=int(os.environ.get('MAX_SEG', '0')))
    parser.add_argument('--enroll-segments', type=int, default=3)
    parser.add_argument('--seed', type=int, default=0)
    parser.add_argument('--layout', choices=('auto', '3dspeaker'), default='auto')
    parser.add_argument('--info-csv', help='3D-Speaker 的 test_utt2info.csv')
    parser.add_argument('--device-enroll', help='只用于注册的设备，逗号分隔，如 PC,IPAD')
    parser.add_argument('--device-test', help='只用于测试的设备，逗号分隔，如 ANDROID,IPHONE')
    parser.add_argument('--durations', default='1,3', help='评测的有声时长档，秒，逗号分隔')
    parser.add_argument('--noise-dir', help='噪声 WAV 目录（如 RIRS_NOISES/pointsource_noises）')
    parser.add_argument('--snr-db', type=float, help='加噪信噪比（dB，按有声帧语音功率计）')
    parser.add_argument('--reverb-dir', help='房间脉冲响应 WAV 目录（如 RIRS_NOISES/real_rirs_isotropic_noises）')
    parser.add_argument('--denoise', help='GTCRN 降噪模型（sherpa-onnx gtcrn_simple.onnx）；不给则不降噪')
    parser.add_argument('--max-speakers', type=int, default=0, help='只取按 id 排序的前 N 个说话人（0=全部）')
    args = parser.parse_args(argv)
    MODEL = args.model
    if args.command == 'selftest':
        cmd_selftest()
        return
    if not args.root:
        parser.error('score/sweep 需要音频目录')
    if args.max_segments < 0 or args.enroll_segments < 1:
        parser.error('--max-segments 必须 ≥0，--enroll-segments 必须 ≥1')
    if args.command == 'score':
        cmd_score(
            args.root,
            session_by=args.session_by,
            max_segments=args.max_segments,
            enroll_segments=args.enroll_segments,
            seed=args.seed,
            layout=args.layout,
            info_csv=args.info_csv,
            device_enroll=args.device_enroll,
            device_test=args.device_test,
            durations=tuple(float(v) for v in args.durations.split(',') if v.strip()),
            noise_dir=args.noise_dir,
            snr_db=args.snr_db,
            reverb_dir=args.reverb_dir,
            denoise=args.denoise,
            max_speakers=args.max_speakers,
        )
    else:
        cmd_sweep(args.root)


if __name__ == '__main__':
    main()
