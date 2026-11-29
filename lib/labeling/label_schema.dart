/// collar.labels/0.1 — the label set and its mapping to the model's 7 classes.
///
/// SINGLE SOURCE OF TRUTH. Mirrors docs/LABELS_SCHEMA.md. **Label ids are frozen:
/// append only, never rename or reuse an id.** Pure Dart (no Flutter) so it can be
/// unit-tested and shared.
library;

const String kLabelSchema = 'collar.labels/0.1';

/// Model A 7-class set (null = no acoustic class applies).
const List<String> kType7 = <String>[
  'breathing', 'coughing', 'dog', 'pant', 'sneezing', 'snoring', 'others',
];

enum LabelKind { point, interval }

/// S6 wearer source. `na` = not applicable (owner/calib markers).
enum LabelSource { self_, otherDog, tv, none, na }

String sourceWire(LabelSource s) => switch (s) {
      LabelSource.self_ => 'self',
      LabelSource.otherDog => 'other_dog',
      LabelSource.tv => 'tv',
      LabelSource.none => 'none',
      LabelSource.na => 'na',
    };

class LabelDef {
  const LabelDef(this.id, this.zh, this.category, this.kind, this.type7, this.source,
      {this.quick = false});

  final String id;
  final String zh;
  final String category; // dog | env | owner | behavior | calib
  final LabelKind kind;
  final String? type7; // one of kType7, or null
  final LabelSource source;
  final bool quick; // shown as a main quick-button (else under "more")

  bool get isInterval => kind == LabelKind.interval;
}

/// Frozen registry. Order = display order. `quick` marks the 6–8 main buttons.
const List<LabelDef> kLabels = <LabelDef>[
  // dog vocalizations (all vocal -> type7 'dog'; cough/sneeze/snore/pant split out)
  LabelDef('bark', '吠叫', 'dog', LabelKind.point, 'dog', LabelSource.self_, quick: true),
  LabelDef('whine', '呜咽', 'dog', LabelKind.point, 'dog', LabelSource.self_, quick: true),
  LabelDef('growl', '低吼', 'dog', LabelKind.point, 'dog', LabelSource.self_, quick: true),
  LabelDef('howl', '嚎叫', 'dog', LabelKind.point, 'dog', LabelSource.self_),
  LabelDef('yelp', '尖叫', 'dog', LabelKind.point, 'dog', LabelSource.self_),
  LabelDef('cough', '咳嗽', 'dog', LabelKind.point, 'coughing', LabelSource.self_),
  LabelDef('sneeze', '打喷嚏', 'dog', LabelKind.point, 'sneezing', LabelSource.self_),
  LabelDef('snore', '打鼾', 'dog', LabelKind.interval, 'snoring', LabelSource.self_),
  LabelDef('pant', '喘气', 'dog', LabelKind.interval, 'pant', LabelSource.self_, quick: true),
  // environment
  LabelDef('doorbell_knock', '门铃/敲门', 'env', LabelKind.point, 'others', LabelSource.none, quick: true),
  LabelDef('delivery', '快递外卖', 'env', LabelKind.point, 'others', LabelSource.none),
  LabelDef('human_speech', '有人说话', 'env', LabelKind.point, 'others', LabelSource.none),
  LabelDef('other_dog', '别的狗叫', 'env', LabelKind.point, 'dog', LabelSource.otherDog, quick: true),
  LabelDef('tv_dog', '电视里的狗叫', 'env', LabelKind.point, 'dog', LabelSource.tv),
  LabelDef('thunder_fireworks', '雷声/烟花', 'env', LabelKind.point, 'others', LabelSource.none),
  LabelDef('appliance', '吸尘器等家电', 'env', LabelKind.point, 'others', LabelSource.none),
  // owner (separation window boundaries)
  LabelDef('owner_leave', '我出门了', 'owner', LabelKind.point, null, LabelSource.na, quick: true),
  LabelDef('owner_return', '我回来了', 'owner', LabelKind.point, null, LabelSource.na),
  // behavior
  LabelDef('scratch_dig', '抓门/刨地', 'behavior', LabelKind.point, null, LabelSource.self_),
  LabelDef('eat_drink', '吃东西/喝水', 'behavior', LabelKind.point, null, LabelSource.self_),
  LabelDef('quiet_negative', '安静无事', 'behavior', LabelKind.interval, null, LabelSource.self_),
  // calibration (auto at session start)
  LabelDef('calib_clap', '拍手(标定)', 'calib', LabelKind.point, null, LabelSource.na),
  LabelDef('calib_silence', '静默5s(标定)', 'calib', LabelKind.interval, null, LabelSource.na),
];

final Map<String, LabelDef> kLabelById = <String, LabelDef>{
  for (final LabelDef d in kLabels) d.id: d,
};

LabelDef? labelDef(String id) => kLabelById[id];

/// Calibration label ids auto-emitted at session start (clap then 5 s silence).
const String kCalibClap = 'calib_clap';
const String kCalibSilence = 'calib_silence';
const double kCalibSilenceSeconds = 5.0;
