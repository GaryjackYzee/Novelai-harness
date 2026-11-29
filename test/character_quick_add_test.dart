import 'package:flutter_test/flutter_test.dart';
import 'package:novelai_harness/data/models/novelai_models.dart';
import 'package:novelai_harness/ui/features/studio/view_models/studio_view_model.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('quick character add supports male and other presets', () {
    final vm = StudioViewModel();
    vm.addCharacterPrompt(gender: NaiCharacterGender.male);
    expect(vm.params.characterPrompts, hasLength(1));
    expect(vm.params.characterPrompts.first.prompt.toLowerCase(), contains('boy'));
    vm.addCharacterPrompt(gender: NaiCharacterGender.other);
    expect(vm.params.characterPrompts, hasLength(2));
    expect(vm.params.characterPrompts.last.prompt, isEmpty);
    vm.dispose();
  });
}
