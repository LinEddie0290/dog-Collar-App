/// 天地図（国家地理信息公共服务平台）のキー（D-082）。
///
/// 中国本土では openstreetmap.org が見られないので、中国で使うときの地図は天地図にする。
/// 天地図は CGCS2000（WGS84 とほぼ同じ）なので、GPS の座標をずらさずにそのまま載せられる。
///
/// キーはコードに書かない（GitHub に上げない）。手元の map_keys.json（.gitignore 済み）に書いて、
///   flutter run --dart-define-from-file=map_keys.json
/// で渡す。map_keys.json の中身：{"TIANDITU_KEY": "（天地図のキー）", "TIANDITU_REVIEW_NO": "GS(…)…号"}
/// キーの取り方：天地図に登録 → 开发资源 → 控制台 →「申请成为个人开发者」→ 我的应用 → 创建新应用
/// （アプリでは「服务端」のキーで通ったという例が多い）。
library;

const String tiandituKey = String.fromEnvironment('TIANDITU_KEY');

/// 審図号（地図の左下に出す決まり）。天地図の地図ページの左下に出ている番号を写す。空なら出さない。
const String tiandituReviewNo = String.fromEnvironment('TIANDITU_REVIEW_NO');

bool get isTiandituConfigured => tiandituKey.isNotEmpty;
