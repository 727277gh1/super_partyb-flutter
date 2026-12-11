#!/usr/bin/env python3
"""离线 CAM++ 声纹评测。

score 以 20 ms RMS 活动帧近似有声帧，按累计有声时长生成 1 s / 3 s 片段；
enrollment 与 test 按相异会话组隔离。默认适配 LibriSpeech
目录 `<speaker>/<chapter>/<speaker>-<chapter>-<utterance>.flac`，以 chapter 目录作为
会话代理（数据集没有显式录音 session 标签，不能保证跨日/跨设备独立）。RMS 门控不是
神经 VAD，结果仅是开发期对照，不可当作目标设备的 FAR/FRR 保证。

用法：
  python eval.py score <音频目录> [--session-by parent|filename]
  python eval.py sweep <音频目录>
  python eval.py selftest

平铺目录可用 `--session-by filename`（每个文件视作独立录音会话）。若一个会话
跨多个目录/文件，应先整理目录，或不要把文件级分组误称为独立会话。
环境变量：SPK_BY_DIR=1 按文件直接父目录取说话人；MAX_SEG=N 限制每个
speaker/session 最多评测片段数（便于快速抽样，不改变会话隔离）。
"""

import argparse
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
MODEL = os.path.join(
    os.path.dirname(__file__),
    '../../packages/spb_platform/assets/speaker/campplus-cn.onnx',
)
_extractor = None


def _get_extractor():
    global _extractor
    if _extractor is None:
        config = so.SpeakerEmbeddingExtractorConfig(model=MODEL, num_threads=2)
        _extractor = so.SpeakerEmbeddingExtractor(config)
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

    Internal pauses up to one second remain in the PCM passed to CAM++; longer gaps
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
                for pcm, _voiced_seconds in voiced_windows(load(path), target_seconds):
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


def cmd_score(root, *, session_by='parent', max_segments=0, enroll_segments=3, seed=0, **_):
    grouped = speakers(root, session_by=session_by)
    if not grouped:
        raise SystemExit(f'未找到 WAV/FLAC 文件：{root}')
    session_counts = [len(sessions) for sessions in grouped.values()]
    print(
        f'data: {len(grouped)} speaker groups, '
        f'{sum(session_counts)} session groups (parent-directory proxies); '
        f'session_by={session_by}; '
        f'speaker_by_dir={os.environ.get("SPK_BY_DIR") == "1"}'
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
    embedded = {
        seconds: _embed_sessions(grouped, seconds, max_segments)
        for seconds in (1.0, 3.0)
    }
    for seconds in (1.0, 3.0):
        session_vectors = embedded[seconds]
        references = {}
        tests = {}
        skipped_sessions = 0
        for sid, sessions in session_vectors.items():
            enroll_session = enroll_session_by_speaker[sid]
            enroll, held_out_sessions = _partition_sessions(sessions, enroll_session)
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
                session for session, values in session_vectors[sid].items()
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
        # These are the current experimental app thresholds, not values selected from
        # this same evaluation set. Threshold selection and final test must be separate.
        threshold = 0.45 if seconds < 2 else 0.72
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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('score', 'sweep', 'selftest'))
    parser.add_argument('root', nargs='?', help='WAV/FLAC 根目录')
    parser.add_argument('--session-by', choices=('parent', 'filename'), default='parent')
    parser.add_argument('--max-segments', type=int, default=int(os.environ.get('MAX_SEG', '0')))
    parser.add_argument('--enroll-segments', type=int, default=3)
    parser.add_argument('--seed', type=int, default=0)
    args = parser.parse_args(argv)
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
        )
    else:
        cmd_sweep(args.root)


if __name__ == '__main__':
    main()
