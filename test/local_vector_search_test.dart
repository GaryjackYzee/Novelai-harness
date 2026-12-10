import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_harness/data/services/local_vector_search.dart';

void main() {
  test('ranks semantically related Chinese and English prompt text', () {
    final docs = <String>[
      '银发少女，白色水手服，蓝色眼睛',
      '红色长发，黑色礼服，夜景',
      '1girl, silver hair, blue eyes, white serafuku',
      'mecha, robot, city ruins',
    ];
    final hits = LocalVectorSearch.instance.rank(
      docs,
      '银发水手服',
      (item) => item,
      limit: 4,
      minScore: 0.05,
    );
    expect(hits, isNotEmpty);
    expect(hits.first.item, contains('银发'));
  });
}
