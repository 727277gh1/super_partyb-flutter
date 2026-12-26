// 连续语音离线评测工具（V0 基线，不调用任何 provider）。
//
// 用法（仓库根目录执行）：
//   dart run tools/voice_eval.dart --self-test
//   dart run tools/voice_eval.dart --labels L.json --predictions P.json [--split test] [--json]
//
// 输入形状：
//   {"cases":[{"id","split":"train|calibration|test","speaker","device",
//              "expected_intent","tags":[...],"text":...}]}          ← 标注
//   {"cases":[{"id","policy_version","predicted_intent","send_score",
//              "executed_send","model_error":...}]}                   ← 预测
//
// 纪律：
// - 只输出统计、分组和假案例 ID；**从不输出**标注里的 `text`、预测正文或任何模型输入。
// - 不实现分类器、不连网、不校准阈值；合成数据结论不能当作真实音频证据。
// - risk-coverage 的选取规则是 `send_score >= t`，分母为所选 split 的全部机会；
//   risk 为选中集合中「预期非发送却被执行发送」的比例（误发率）。
// - 零误发时给 95% 单侧二项上界（精确式）与 3/N 近似；非零误发用 Clopper-Pearson 上界。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:spb_domain/spb_domain.dart';

const Set<String> _intents = {
  'append',
  'edit',
  'send',
  'rerecord',
  'cancel',
  'undo',
  'unknown',
};

const Set<String> _splits = {'train', 'calibration', 'test'};

final List<String> _sortedIntents = _intents.toList()..sort();

/// risk-coverage 报告的固定阈值（不据合成数据挑阈值）。
const List<double> _riskThresholds = [0.0, 0.25, 0.5, 0.75, 0.9, 0.95];

const double _confidence = 0.95;

void main(List<String> args) {
  try {
    final options = _Options.parse(args);
    if (options.selfTest) {
      _runSelfTest(options);
      return;
    }
    final labelsFile = options.labelsFile;
    final predictionsFile = options.predictionsFile;
    if (labelsFile == null || predictionsFile == null) {
      throw _UsageException('需要 --labels 与 --predictions，或用 --self-test');
    }
    final dataset = _loadDataset(labelsFile, predictionsFile);
    final report = _evaluate(dataset, split: options.split);
    if (options.json) {
      stdout.writeln(
        const JsonEncoder.withIndent('  ').convert(report.toJson()),
      );
    } else {
      stdout.writeln(report.describe());
    }
    exitCode = 0;
  } on _UsageException catch (error) {
    stderr.writeln('参数错误：${error.message}');
    stderr.writeln(_usage);
    exitCode = 64;
  } on _DataException catch (error) {
    // 数据错误只报位置与字段名，不回显正文。
    stderr.writeln('数据错误：${error.message}');
    exitCode = 65;
  }
}

const String _usage = '''
用法：
  dart run tools/voice_eval.dart --self-test
  dart run tools/voice_eval.dart --labels <labels.json> --predictions <predictions.json>
      [--split test] [--json]
''';

/// 一条标注。`text` 只为验证「报告不泄漏正文」而读取，不参与任何统计。
class _Label {
  _Label({
    required this.id,
    required this.split,
    required this.speaker,
    required this.device,
    required this.expectedIntent,
    required this.tags,
    required this.text,
  });

  factory _Label.fromJson(Map<String, dynamic> json) {
    final id = _requiredString(json, 'id');
    final split = _requiredString(json, 'split');
    if (!_splits.contains(split)) {
      throw _DataException('$id：split 非法');
    }
    final expected = _requiredString(json, 'expected_intent');
    if (!_intents.contains(expected)) {
      throw _DataException('$id：expected_intent 非法');
    }
    final tags = <String>[];
    final rawTags = json['tags'];
    if (rawTags is List) {
      for (final tag in rawTags) {
        if (tag is! String) throw _DataException('$id：tags 元素应为字符串');
        tags.add(tag);
      }
    }
    return _Label(
      id: id,
      split: split,
      speaker: _requiredString(json, 'speaker'),
      device: _requiredString(json, 'device'),
      expectedIntent: expected,
      tags: tags,
      text: _requiredString(json, 'text'),
    );
  }

  final String id;
  final String split;
  final String speaker;
  final String device;
  final String expectedIntent;
  final List<String> tags;
  final String text;
}

/// 一条预测。`send_score` 是策略层的发送候选分数，不是校准后的正确率。
class _Prediction {
  _Prediction({
    required this.id,
    required this.policyVersion,
    required this.predictedIntent,
    required this.sendScore,
    required this.executedSend,
    required this.modelError,
  });

  factory _Prediction.fromJson(Map<String, dynamic> json) {
    final id = _requiredString(json, 'id');
    final predicted = _requiredString(json, 'predicted_intent');
    if (!_intents.contains(predicted)) {
      throw _DataException('$id：predicted_intent 非法');
    }
    final score = json['send_score'];
    if (score is! num || !score.toDouble().isFinite) {
      throw _DataException('$id：send_score 应为有限数值');
    }
    final value = score.toDouble();
    if (value < 0 || value > 1) {
      throw _DataException('$id：send_score 应在 [0,1]');
    }
    final executed = json['executed_send'];
    if (executed is! bool) {
      throw _DataException('$id：executed_send 应为布尔');
    }
    final modelError = json['model_error'];
    if (modelError != null && modelError is! String) {
      throw _DataException('$id：model_error 应为字符串或 null');
    }
    return _Prediction(
      id: id,
      policyVersion: _requiredString(json, 'policy_version'),
      predictedIntent: predicted,
      sendScore: value,
      executedSend: executed,
      modelError: modelError as String?,
    );
  }

  final String id;
  final String policyVersion;
  final String predictedIntent;
  final double sendScore;
  final bool executedSend;
  final String? modelError;
}

class _Case {
  _Case(this.label, this.prediction);

  final _Label label;
  final _Prediction prediction;
}

/// 与 id 无关的评测数据（`--self-test` 用同一条流水线）。
class _Dataset {
  _Dataset(this.cases);

  final List<_Case> cases;
}

class _Options {
  _Options({
    required this.selfTest,
    required this.labelsFile,
    required this.predictionsFile,
    required this.casesFile,
    required this.split,
    required this.json,
  });

  factory _Options.parse(List<String> args) {
    final scriptDir = File(Platform.script.toFilePath()).parent.path;
    var selfTest = false;
    var json = false;
    String? labels;
    String? predictions;
    var cases = '$scriptDir/voice_eval_cases.json';
    var split = 'test';
    for (var i = 0; i < args.length; i++) {
      switch (args[i]) {
        case '--self-test':
          selfTest = true;
        case '--json':
          json = true;
        case '--labels':
          labels = _value(args, ++i, '--labels');
        case '--predictions':
          predictions = _value(args, ++i, '--predictions');
        case '--cases':
          cases = _value(args, ++i, '--cases');
        case '--split':
          split = _value(args, ++i, '--split');
          if (!_splits.contains(split)) {
            throw _UsageException('split 非法：$split');
          }
        case '--help':
          stdout.writeln(_usage);
          exit(0);
        default:
          throw _UsageException('未知参数：${args[i]}');
      }
    }
    if (!selfTest && (labels == null || predictions == null)) {
      throw _UsageException('需要 --labels 与 --predictions，或用 --self-test');
    }
    return _Options(
      selfTest: selfTest,
      labelsFile: labels,
      predictionsFile: predictions,
      casesFile: cases,
      split: split,
      json: json,
    );
  }

  final bool selfTest;
  final String? labelsFile;
  final String? predictionsFile;
  final String casesFile;
  final String split;
  final bool json;
}

/// 加载 self-test 的合并样例（含 labels/predictions 与期望值）。
_Dataset _loadCases(String path) {
  final raw = _readJson(path);
  return _datasetFromMaps(
    _caseList(raw['labels'], 'labels'),
    _caseList(raw['predictions'], 'predictions'),
  );
}

/// 加载外部标注与预测（分别给文件）。
_Dataset _loadDataset(String labelsPath, String predictionsPath) =>
    _datasetFromMaps(
      _caseList(_readJson(labelsPath), 'labels'),
      _caseList(_readJson(predictionsPath), 'predictions'),
    );

_Dataset _datasetFromMaps(
  List<Map<String, dynamic>> labelMaps,
  List<Map<String, dynamic>> predictionMaps,
) {
  final labels = <String, _Label>{};
  for (final raw in labelMaps) {
    final label = _Label.fromJson(raw);
    if (labels.containsKey(label.id)) {
      throw _DataException('重复的标注 id：${label.id}');
    }
    labels[label.id] = label;
  }
  final predictions = <String, _Prediction>{};
  for (final raw in predictionMaps) {
    final prediction = _Prediction.fromJson(raw);
    if (predictions.containsKey(prediction.id)) {
      throw _DataException('重复的预测 id：${prediction.id}');
    }
    predictions[prediction.id] = prediction;
  }
  for (final id in predictions.keys) {
    if (!labels.containsKey(id)) throw _DataException('预测缺少对应标注：$id');
  }
  final cases = <_Case>[];
  for (final label in labels.values) {
    final prediction = predictions[label.id];
    if (prediction == null) {
      throw _DataException('标注缺少对应预测：${label.id}');
    }
    cases.add(_Case(label, prediction));
  }
  return _Dataset(cases);
}

Map<String, dynamic> _readJson(String path) {
  final file = File(path);
  if (!file.existsSync()) throw _DataException('文件不存在：$path');
  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map<String, dynamic>) {
    throw _DataException('$path 顶层应为对象');
  }
  return decoded;
}

/// 读取 `{"cases":[...]}` 容器；`label` 只用于报错定位。
List<Map<String, dynamic>> _caseList(Object? container, String label) {
  if (container is! Map<String, dynamic>) {
    throw _DataException('缺少 $label 对象（${container.runtimeType}）');
  }
  final cases = container['cases'];
  if (cases is! List) throw _DataException('$label.cases 应为数组');
  return cases
      .map((item) {
        if (item is! Map<String, dynamic>) {
          throw _DataException('$label.cases 元素应为对象');
        }
        return item;
      })
      .toList(growable: false);
}

String _requiredString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw _DataException('$key 应为非空字符串（${value.runtimeType}）');
  }
  return value;
}

String _value(List<String> args, int index, String flag) {
  if (index >= args.length) throw _UsageException('$flag 缺少取值');
  return args[index];
}

class _UsageException implements Exception {
  _UsageException(this.message);

  final String message;
}

class _DataException implements Exception {
  _DataException(this.message);

  final String message;
}

/// 单个意图的统计；分母为 0 时报 n/a 而不是 0。
class _IntentScore {
  _IntentScore({
    required this.intent,
    required this.predicted,
    required this.expected,
    required this.correct,
  });

  final String intent;
  final int predicted;
  final int expected;
  final int correct;

  double? get precision => predicted == 0 ? null : correct / predicted;
  double? get recall => expected == 0 ? null : correct / expected;
  double? get f1 {
    final p = precision;
    final r = recall;
    if (p == null || r == null || p + r == 0) return null;
    return 2 * p * r / (p + r);
  }

  Map<String, dynamic> toJson() => {
    'intent': intent,
    'predicted': predicted,
    'expected': expected,
    'correct': correct,
    'precision': precision,
    'recall': recall,
    'f1': f1,
  };
}

class _RiskPoint {
  _RiskPoint({
    required this.threshold,
    required this.selected,
    required this.falsePositive,
    required this.opportunities,
  });

  final double threshold;
  final int selected;
  final int falsePositive;
  final int opportunities;

  double get coverage => opportunities == 0 ? 0 : selected / opportunities;
  double? get risk => selected == 0 ? null : falsePositive / selected;

  Map<String, dynamic> toJson() => {
    'threshold': threshold,
    'selected': selected,
    'coverage': coverage,
    'risk': risk,
  };
}

class _GroupStats {
  _GroupStats(this.key);

  final String key;
  int count = 0;
  int unknown = 0;
  int executedSends = 0;
  int falsePositiveSends = 0;

  Map<String, dynamic> toJson() => {
    'count': count,
    'unknown_ratio': count == 0 ? 0.0 : unknown / count,
    'executed_sends': executedSends,
    'false_positive_sends': falsePositiveSends,
  };
}

/// 评测报告。所有数字都来自输入数据；这里不做阈值选择或校准。
class _Report {
  _Report({
    required this.split,
    required this.totalCases,
    required this.splitCounts,
    required this.cases,
    required this.intents,
    required this.unknownRatio,
    required this.executedSends,
    required this.falsePositiveSends,
    required this.missedSends,
    required this.riskCoverage,
    required this.falsePositiveIds,
    required this.modelErrors,
    required this.bySpeaker,
    required this.byDevice,
    required this.byPolicy,
    required this.bounds,
  });

  final String split;
  final int totalCases;
  final Map<String, int> splitCounts;
  final int cases;
  final List<_IntentScore> intents;
  final double unknownRatio;
  final int executedSends;
  final int falsePositiveSends;
  final int missedSends;
  final List<_RiskPoint> riskCoverage;
  final List<String> falsePositiveIds;
  final Map<String, int> modelErrors;
  final Map<String, _GroupStats> bySpeaker;
  final Map<String, _GroupStats> byDevice;
  final Map<String, _GroupStats> byPolicy;
  final _Bounds bounds;

  Map<String, dynamic> toJson() => {
    'split': split,
    'total_cases': totalCases,
    'split_counts': splitCounts,
    'evaluated_cases': cases,
    'unknown_ratio': unknownRatio,
    'executed_sends': executedSends,
    'send_false_positive': falsePositiveSends,
    'send_missed': missedSends,
    'send_false_positive_ids': falsePositiveIds,
    'intents': [for (final score in intents) score.toJson()],
    'risk_coverage': [for (final point in riskCoverage) point.toJson()],
    'model_errors': modelErrors,
    'by_speaker': {
      for (final entry in bySpeaker.entries) entry.key: entry.value.toJson(),
    },
    'by_device': {
      for (final entry in byDevice.entries) entry.key: entry.value.toJson(),
    },
    'by_policy': {
      for (final entry in byPolicy.entries) entry.key: entry.value.toJson(),
    },
    'bounds': bounds.toJson(),
  };

  String describe() {
    final buffer = StringBuffer()
      ..writeln('语音意图离线评测（离线性/合成数据，不是真实音频证据，也不代表路由已实现）')
      ..writeln(
        '样本：total=$totalCases'
        '（train=${splitCounts['train'] ?? 0} / '
        'calibration=${splitCounts['calibration'] ?? 0} / '
        'test=${splitCounts['test'] ?? 0}）',
      )
      ..writeln('评测 split=$split：n=$cases')
      ..writeln('unknown 比例：${_ratio(unknownRatio)}')
      ..writeln(
        '发送：已执行=$executedSends，误发=$falsePositiveSends，'
        '漏发=$missedSends',
      )
      ..writeln('意图 precision/recall/f1（split=$split）');
    for (final score in intents) {
      buffer.writeln(
        '  ${score.intent.padRight(9)} '
        'P=${_nullable(score.precision)} '
        'R=${_nullable(score.recall)} '
        'F1=${_nullable(score.f1)}'
        '（预测 ${score.predicted} / 实际 ${score.expected} / 命中 ${score.correct}）',
      );
    }
    buffer.writeln('risk-coverage（按 send_score 选择，分母为全部机会）');
    for (final point in riskCoverage) {
      buffer.writeln(
        '  t=${point.threshold.toStringAsFixed(2)} '
        '覆盖=${_ratio(point.coverage)} '
        '风险=${point.risk == null ? 'n/a' : _ratio(point.risk!)}'
        '（选中 ${point.selected}）',
      );
    }
    buffer
      ..writeln('发送错误上界（${(_confidence * 100).toStringAsFixed(0)}% 单侧二项）')
      ..writeln(
        '  已执行发送：n=${bounds.executedN}，误发=${bounds.executedErrors}，'
        '精确上界=${_ratio(bounds.executedUpper)}',
      )
      ..writeln(
        '  全部机会：n=${bounds.allN}，误发=${bounds.allErrors}，'
        '${bounds.allErrors == 0 ? '精确上界=${_ratio(bounds.allUpper)}，3/N≈${_ratio(bounds.allApprox)}' : '精确上界（Clopper-Pearson）=${_ratio(bounds.allUpper)}（3/N 仅用于零误发）'}',
      )
      ..writeln('分组（speaker）：${_groupLine(bySpeaker)}')
      ..writeln('分组（device）：${_groupLine(byDevice)}')
      ..writeln('策略版本（policy_version）：${_groupLine(byPolicy)}')
      ..writeln(
        '误发案例 ID：${falsePositiveIds.isEmpty ? '无' : falsePositiveIds.join(', ')}',
      )
      ..writeln(
        '模型错误类别：${modelErrors.isEmpty ? '无' : modelErrors.entries.map((entry) => '${entry.key}=${entry.value}').join(', ')}',
      )
      ..writeln(
        '提示：合成样本、假预测与假接口只能验证统计口径；'
        'ASR 漏否定词/疑问标点/停顿收句必须用真实音频另行评测。',
      );
    return buffer.toString().trimRight();
  }

  String _groupLine(Map<String, _GroupStats> groups) {
    if (groups.isEmpty) return '无';
    return groups.entries
        .map(
          (entry) =>
              '${entry.key}'
              '(n=${entry.value.count}, '
              'unknown=${_ratio(entry.value.count == 0 ? 0 : entry.value.unknown / entry.value.count)}, '
              '误发=${entry.value.falsePositiveSends}/${entry.value.executedSends})',
        )
        .join('；');
  }
}

class _Bounds {
  _Bounds({
    required this.executedN,
    required this.executedErrors,
    required this.executedUpper,
    required this.allN,
    required this.allErrors,
    required this.allUpper,
    required this.allApprox,
  });

  final int executedN;
  final int executedErrors;
  final double executedUpper;
  final int allN;
  final int allErrors;
  final double allUpper;
  final double allApprox;

  Map<String, dynamic> toJson() => {
    'confidence': _confidence,
    'executed': {
      'n': executedN,
      'errors': executedErrors,
      'upper': executedUpper,
    },
    'all_opportunities': {
      'n': allN,
      'errors': allErrors,
      'upper': allUpper,
      'three_over_n': allApprox,
    },
  };
}

_Report _evaluate(_Dataset dataset, {required String split}) {
  final selected = dataset.cases
      .where((item) => item.label.split == split)
      .toList(growable: false);
  final splitCounts = <String, int>{};
  for (final item in dataset.cases) {
    splitCounts[item.label.split] = (splitCounts[item.label.split] ?? 0) + 1;
  }

  final predictedCounts = <String, int>{};
  final expectedCounts = <String, int>{};
  final correctCounts = <String, int>{};
  for (final item in selected) {
    final predicted = item.prediction.predictedIntent;
    final expected = item.label.expectedIntent;
    predictedCounts[predicted] = (predictedCounts[predicted] ?? 0) + 1;
    expectedCounts[expected] = (expectedCounts[expected] ?? 0) + 1;
    if (predicted == expected) {
      correctCounts[expected] = (correctCounts[expected] ?? 0) + 1;
    }
  }

  var executedSends = 0;
  var falsePositiveSends = 0;
  var missedSends = 0;
  var unknown = 0;
  final falsePositiveIds = <String>[];
  final modelErrors = <String, int>{};
  final bySpeaker = <String, _GroupStats>{};
  final byDevice = <String, _GroupStats>{};
  final byPolicy = <String, _GroupStats>{};
  for (final item in selected) {
    final prediction = item.prediction;
    final groupTriple = [
      (bySpeaker, item.label.speaker),
      (byDevice, item.label.device),
      (byPolicy, prediction.policyVersion),
    ];
    for (final (groups, key) in groupTriple) {
      final stats = groups.putIfAbsent(key, () => _GroupStats(key));
      stats.count += 1;
      if (prediction.predictedIntent == 'unknown') stats.unknown += 1;
      if (prediction.executedSend) stats.executedSends += 1;
      final isFalsePositive =
          prediction.executedSend && item.label.expectedIntent != 'send';
      if (isFalsePositive) stats.falsePositiveSends += 1;
    }
    if (prediction.predictedIntent == 'unknown') unknown += 1;
    if (prediction.executedSend) {
      executedSends += 1;
      if (item.label.expectedIntent != 'send') {
        falsePositiveSends += 1;
        falsePositiveIds.add(item.label.id);
      }
    } else if (item.label.expectedIntent == 'send') {
      missedSends += 1;
    }
    final error = prediction.modelError;
    if (error != null) modelErrors[error] = (modelErrors[error] ?? 0) + 1;
  }

  final intents = [
    for (final intent in _sortedIntents)
      _IntentScore(
        intent: intent,
        predicted: predictedCounts[intent] ?? 0,
        expected: expectedCounts[intent] ?? 0,
        correct: correctCounts[intent] ?? 0,
      ),
  ];

  final riskCoverage = [
    for (final threshold in _riskThresholds)
      _RiskPoint(
        threshold: threshold,
        selected: selected
            .where((item) => item.prediction.sendScore >= threshold)
            .length,
        falsePositive: selected
            .where(
              (item) =>
                  item.prediction.sendScore >= threshold &&
                  item.prediction.executedSend &&
                  item.label.expectedIntent != 'send',
            )
            .length,
        opportunities: selected.length,
      ),
  ];

  return _Report(
    split: split,
    totalCases: dataset.cases.length,
    splitCounts: splitCounts,
    cases: selected.length,
    intents: intents,
    unknownRatio: selected.isEmpty ? 0 : unknown / selected.length,
    executedSends: executedSends,
    falsePositiveSends: falsePositiveSends,
    missedSends: missedSends,
    riskCoverage: riskCoverage,
    falsePositiveIds: falsePositiveIds,
    modelErrors: modelErrors,
    bySpeaker: bySpeaker,
    byDevice: byDevice,
    byPolicy: byPolicy,
    bounds: _Bounds(
      executedN: executedSends,
      executedErrors: falsePositiveSends,
      executedUpper: executedSends == 0
          ? double.nan
          : binomialUpper(_confidence, falsePositiveSends, executedSends),
      allN: selected.length,
      allErrors: falsePositiveSends,
      allUpper: selected.isEmpty
          ? double.nan
          : binomialUpper(_confidence, falsePositiveSends, selected.length),
      allApprox: selected.isEmpty ? double.nan : 3 / selected.length,
    ),
  );
}

/// 单侧 `confidence` 二项上界（Clopper-Pearson 形式）。
///
/// 解 `P(X <= errors; n, p) = 1 - confidence` 的最大 p。`errors == 0` 时退化为
/// `1 - (1-confidence)^(1/n)`，与 3/N 近似一起用于零误发样本的保守估计。
double binomialUpper(double confidence, int errors, int n) {
  if (n <= 0) throw ArgumentError('n 必须为正');
  if (errors < 0 || errors > n) throw ArgumentError('errors 超出范围');
  if (errors == n) return 1.0;
  if (errors == 0) {
    return 1.0 - math.pow(1.0 - confidence, 1.0 / n).toDouble();
  }
  final target = 1.0 - confidence;
  var low = 0.0;
  var high = 1.0;
  for (var i = 0; i < 200; i++) {
    final middle = (low + high) / 2;
    if (_binomialCdf(errors, n, middle) > target) {
      low = middle;
    } else {
      high = middle;
    }
  }
  return high;
}

/// `P(X <= k)`，二项分布，迭代项避免阶乘溢出。
double _binomialCdf(int k, int n, double p) {
  if (p <= 0) return 1.0;
  if (p >= 1) return k >= n ? 1.0 : 0.0;
  final logP = math.log(p);
  final logQ = math.log(1 - p);
  var sum = 0.0;
  for (var i = 0; i <= k; i++) {
    sum += math.exp(_logChoose(n, i) + i * logP + (n - i) * logQ);
  }
  return sum;
}

double _logChoose(int n, int k) {
  final limit = math.min(k, n - k);
  var total = 0.0;
  for (var i = 1; i <= limit; i++) {
    total += math.log(n - limit + i) - math.log(i);
  }
  return total;
}

String _ratio(double value) {
  if (!value.isFinite) return 'n/a';
  return value.toStringAsFixed(3);
}

String _nullable(double? value) => value == null ? 'n/a' : _ratio(value);

/// `--self-test`：验证统计口径、上界公式与「不输出正文」，不评估模型质量。
const _policyContext = VoiceSendContext(
  accountId: 'synthetic-user',
  sessionId: 'synthetic-session',
  draftText: '合成草稿，不含真实用户内容',
  revision: 1,
  echoedRevision: 1,
  attachmentVersion: 0,
);

void _runSelfTest(_Options options) {
  final dataset = _loadCases(options.casesFile);
  final raw = _readJson(options.casesFile);
  final expectations = raw['expectations'];
  if (expectations is! Map<String, dynamic>) {
    throw _DataException('self-test 样例缺少 expectations');
  }
  final report = _evaluate(dataset, split: 'test');
  final failures = <String>[];

  void check(String name, bool condition) {
    if (!condition) failures.add(name);
  }

  void checkNear(String name, num actual, num expected) {
    if ((actual - expected).abs() > 1e-6) {
      failures.add('$name（实际 $actual，期望 $expected）');
    }
  }

  check(
    'total_cases',
    report.totalCases == (expectations['total_cases'] as num).toInt(),
  );
  check(
    'test_cases',
    report.cases == (expectations['test_cases'] as num).toInt(),
  );
  checkNear(
    'test_unknown_ratio',
    report.unknownRatio,
    expectations['test_unknown_ratio'] as num,
  );
  check(
    'test_executed_sends',
    report.executedSends ==
        (expectations['test_executed_sends'] as num).toInt(),
  );
  check(
    'test_send_false_positive',
    report.falsePositiveSends ==
        (expectations['test_send_false_positive'] as num).toInt(),
  );
  check(
    'test_send_missed',
    report.missedSends == (expectations['test_send_missed'] as num).toInt(),
  );

  // 每个意图的 precision/recall 都有明确分母；无样本时报 n/a。
  for (final score in report.intents) {
    if (score.predicted == 0)
      check('${score.intent}_precision_n/a', score.precision == null);
    if (score.expected == 0)
      check('${score.intent}_recall_n/a', score.recall == null);
  }
  final edit = report.intents.firstWhere((score) => score.intent == 'edit');
  checkNear('edit_precision', edit.precision ?? -1, 1.0);
  checkNear('edit_recall', edit.recall ?? -1, 2 / 3);
  final send = report.intents.firstWhere((score) => score.intent == 'send');
  checkNear('send_precision', send.precision ?? -1, 1.0);
  checkNear('send_recall', send.recall ?? -1, 1.0);

  // risk-coverage：阈值升高，覆盖率不增；选中集合的误发率随阈值下降。
  for (var i = 1; i < report.riskCoverage.length; i++) {
    final previous = report.riskCoverage[i - 1];
    final current = report.riskCoverage[i];
    check(
      'coverage_monotone_${current.threshold}',
      current.coverage <= previous.coverage + 1e-12,
    );
  }
  final t05 = report.riskCoverage.firstWhere((point) => point.threshold == 0.5);
  final t09 = report.riskCoverage.firstWhere((point) => point.threshold == 0.9);
  checkNear(
    'coverage_at_0.5',
    t05.coverage,
    expectations['test_coverage_at_0_5'] as num,
  );
  checkNear(
    'risk_at_0.5',
    t05.risk ?? -1,
    expectations['test_risk_at_0_5'] as num,
  );
  checkNear(
    'coverage_at_0.9',
    t09.coverage,
    expectations['test_coverage_at_0_9'] as num,
  );
  checkNear(
    'risk_at_0.9',
    t09.risk ?? -1,
    expectations['test_risk_at_0_9'] as num,
  );

  // 零误发上界：精确式单调、与 3/N 近似可比、已知值正确。
  for (final n in [1, 2, 5, 10, 20, 50]) {
    final upper = binomialUpper(0.95, 0, n);
    check('zero_bound_range_$n', upper > 0 && upper <= 1);
    // 样本越多上界越紧：f(n) 随 n 单调不增。
    check('zero_bound_decreasing_$n', upper >= binomialUpper(0.95, 0, n + 1));
    if (n >= 10) {
      // 3/N 只是零误发的保守粗估；精确式应不大于它。
      check('zero_bound_le_3n_$n', upper <= 3 / n + 1e-9);
    }
  }
  final n20 = binomialUpper(0.95, 0, 20);
  checkNear(
    'bounds_n20_upper95',
    n20,
    expectations['bounds_n20_upper95'] as num,
  );
  check(
    'nonzero_bound_edges',
    binomialUpper(0.95, 0, 7) < binomialUpper(0.95, 1, 7) &&
        binomialUpper(0.95, 7, 7) == 1.0,
  );
  check(
    'all_upper_not_below_point',
    report.bounds.allUpper >= report.bounds.allErrors / report.bounds.allN,
  );

  // 数据校验：重复 id 与缺失预测必须报错。
  final duplicate = <Map<String, dynamic>>[
    ..._caseList(raw['predictions'], 'predictions'),
    _caseList(raw['predictions'], 'predictions').first,
  ];
  check(
    'duplicate_prediction_rejected',
    _throwsData(
      () => _datasetFromMaps(_caseList(raw['labels'], 'labels'), duplicate),
    ),
  );
  check(
    'missing_prediction_rejected',
    _throwsData(
      () => _datasetFromMaps(
        _caseList(raw['labels'], 'labels'),
        _caseList(raw['predictions'], 'predictions').sublist(1),
      ),
    ),
  );

  // ---- V3b 发送门控对照（仍全是合成文本，不构成真实音频认证） ----
  check(
    'policy_strict_closed_set',
    matchStrictVoiceSend('发送').matched &&
        !matchStrictVoiceSend('不发送').matched &&
        !matchStrictVoiceSend('发送吗').matched &&
        !matchStrictVoiceSend('把“发送”翻译一下').matched,
  );
  final disabled = authorizeVoiceSend(
    settings: const VoiceSendSettings(),
    context: _policyContext,
    rawTranscript: '发送',
  );
  check(
    'policy_default_off',
    !disabled.allowed && disabled.rejection == VoiceSendRejection.disabled,
  );
  final unknownVoiceprint = authorizeVoiceSend(
    settings: const VoiceSendSettings(
      enabled: true,
      voiceprintFilterEnabled: true,
    ),
    context: _policyContext,
    rawTranscript: '发送',
    voiceprint: VoiceprintEvidence.unknown,
  );
  check(
    'policy_voiceprint_unknown_rejected',
    !unknownVoiceprint.allowed &&
        unknownVoiceprint.rejection == VoiceSendRejection.voiceprintUnknown,
  );
  const shadowGate = NaturalLanguageSendGate();
  check(
    'policy_natural_language_default_not_enforceable',
    !shadowGate.canEnforce,
  );
  check(
    'policy_shadow_never_executes',
    !shadowGate.evaluate('就按这个发出去吧').enforced,
  );
  check(
    'policy_natural_language_partial_evidence_not_enforceable',
    !const NaturalLanguageSendGate(
          calibration: VoiceSendCalibrationEvidence(
            jevCalibrationCandidate: true,
          ),
          enforceEnabled: true,
        ).canEnforce &&
        !const NaturalLanguageSendGate(
          calibration: VoiceSendCalibrationEvidence(reviewedLocalRules: true),
          enforceEnabled: true,
        ).canEnforce,
  );

  // 报告不得包含任何标注正文：正文只用于这条断言。
  final textReport = report.describe();
  final jsonReport = const JsonEncoder().convert(report.toJson());
  for (final label in dataset.cases.map((item) => item.label)) {
    check('no_text_leak_${label.id}', !textReport.contains(label.text));
    check('no_text_leak_json_${label.id}', !jsonReport.contains(label.text));
  }
  check(
    'no_sensitive_placeholder',
    !textReport.contains('正文勿输出') && !jsonReport.contains('正文勿输出'),
  );

  if (failures.isNotEmpty) {
    stderr.writeln('自检失败 ${failures.length} 项：${failures.join('；')}');
    exitCode = 1;
    return;
  }

  stdout
    ..writeln(textReport)
    ..writeln()
    ..writeln(
      '自检通过：${report.totalCases} 条合成案例、'
      '统计口径、risk-coverage、零误发上界、正文脱敏与发送门控对照均已核对。',
    );
  exitCode = 0;
}

bool _throwsData(void Function() action) {
  try {
    action();
    return false;
  } on _DataException {
    return true;
  }
}
