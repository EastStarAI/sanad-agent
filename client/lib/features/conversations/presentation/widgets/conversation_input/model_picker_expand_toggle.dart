import 'package:sanad_client/shared/widgets/picker/picker.dart';

export 'package:sanad_client/shared/widgets/picker/picker.dart'
    show PickerExpandToggle;

/// Expand or collapse affordance for one provider section in the model
/// picker. The widget moved to the shared picker parts; this name stays
/// as its alias so the dialog and its tests keep working unchanged.
typedef ModelPickerExpandToggle = PickerExpandToggle;
