// Typed dart:ffi bindings for include/chameleon_core.h (the subset the app uses).
// A full binding set can be regenerated with ffigen (see ffigen.yaml).
import 'dart:ffi';

import 'package:ffi/ffi.dart';

typedef H = Pointer<Void>;
typedef S = Pointer<Utf8>;

class CoreBindings {
  CoreBindings(DynamicLibrary l)
      : lastError = l.lookupFunction<S Function(), S Function()>('cc_last_error'),
        stringFree = l.lookupFunction<Void Function(S), void Function(S)>('cc_string_free'),
        fontsCatalogJson = l.lookupFunction<S Function(), S Function()>('cc_fonts_catalog_json'),
        fontsRegisterBytes = l.lookupFunction<Int32 Function(S, Int32, Pointer<Uint8>, Size), int Function(S, int, Pointer<Uint8>, int)>('cc_fonts_register_bytes'),
        textBackend = l.lookupFunction<Int32 Function(), int Function()>('cc_text_backend'),
        documentNew = l.lookupFunction<H Function(Int32), H Function(int)>('cc_document_new'),
        documentFromJson = l.lookupFunction<H Function(S), H Function(S)>('cc_document_from_json'),
        documentToJson = l.lookupFunction<S Function(H), S Function(H)>('cc_document_to_json'),
        documentFree = l.lookupFunction<Void Function(H), void Function(H)>('cc_document_free'),
        documentRevision = l.lookupFunction<Uint64 Function(H), int Function(H)>('cc_document_revision'),
        documentSet = l.lookupFunction<Int32 Function(H, S, S), int Function(H, S, S)>('cc_document_set'),
        documentBeginGroup = l.lookupFunction<Void Function(H), void Function(H)>('cc_document_begin_group'),
        documentEndGroup = l.lookupFunction<Void Function(H), void Function(H)>('cc_document_end_group'),
        documentCanUndo = l.lookupFunction<Int32 Function(H), int Function(H)>('cc_document_can_undo'),
        documentCanRedo = l.lookupFunction<Int32 Function(H), int Function(H)>('cc_document_can_redo'),
        documentUndo = l.lookupFunction<Int32 Function(H), int Function(H)>('cc_document_undo'),
        documentRedo = l.lookupFunction<Int32 Function(H), int Function(H)>('cc_document_redo'),
        documentApplyTemplate = l.lookupFunction<Int32 Function(H, S), int Function(H, S)>('cc_document_apply_template'),
        documentMakeTemplate = l.lookupFunction<S Function(H, S), S Function(H, S)>('cc_document_make_template'),
        layoutJson = l.lookupFunction<S Function(H), S Function(H)>('cc_layout_json'),
        retargetJson = l.lookupFunction<S Function(H, S), S Function(H, S)>('cc_document_retarget_json'),
        snapCaptionJson = l.lookupFunction<S Function(H, Double, Double, Double, Double), S Function(H, double, double, double, double)>('cc_snap_caption_json'),
        rendererNew = l.lookupFunction<H Function(Uint32), H Function(int)>('cc_renderer_new'),
        rendererFree = l.lookupFunction<Void Function(H), void Function(H)>('cc_renderer_free'),
        rendererSetAsset = l.lookupFunction<Int32 Function(H, S, S), int Function(H, S, S)>('cc_renderer_set_asset'),
        renderPreviewRgba = l.lookupFunction<Int32 Function(H, H, Uint32, Uint32, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Uint32>),
            int Function(H, H, int, int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Uint32>)>('cc_render_preview_rgba'),
        renderLayersRgba = l.lookupFunction<
            Int32 Function(H, H, Uint32, Uint32, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Uint32>),
            int Function(H, H, int, int, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Uint32>)>('cc_render_layers_rgba'),
        previewRequest = l.lookupFunction<Int32 Function(H, H, Uint32, Uint32), int Function(H, H, int, int)>('cc_preview_request'),
        previewCopy = l.lookupFunction<Int32 Function(H, Uint64, Pointer<Uint8>, Size, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint64>, Pointer<Double>),
            int Function(H, int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint64>, Pointer<Double>)>('cc_preview_copy'),
        storeOpen = l.lookupFunction<H Function(S), H Function(S)>('cc_store_open'),
        storeListDesigns = l.lookupFunction<S Function(H), S Function(H)>('cc_store_list_designs_json'),
        storeGetDesign = l.lookupFunction<S Function(H, S), S Function(H, S)>('cc_store_get_design'),
        storePutDesign = l.lookupFunction<Int32 Function(H, S), int Function(H, S)>('cc_store_put_design'),
        storeDeleteDesign = l.lookupFunction<Int32 Function(H, S), int Function(H, S)>('cc_store_delete_design'),
        storeListTemplates = l.lookupFunction<S Function(H, S), S Function(H, S)>('cc_store_list_templates_json'),
        storePutTemplate = l.lookupFunction<Int32 Function(H, S), int Function(H, S)>('cc_store_put_template'),
        storeDeleteTemplate = l.lookupFunction<Int32 Function(H, S), int Function(H, S)>('cc_store_delete_template'),
        storeRegisterAsset = l.lookupFunction<Int32 Function(H, S, S, S), int Function(H, S, S, S)>('cc_store_register_asset'),
        storeSetPref = l.lookupFunction<Int32 Function(H, S, S), int Function(H, S, S)>('cc_store_set_pref'),
        storeGetPref = l.lookupFunction<S Function(H, S), S Function(H, S)>('cc_store_get_pref'),
        cropRgba = l.lookupFunction<Int32 Function(Pointer<Uint8>, Int32, Int32, Int32, Int32, Int32, Int32, Pointer<Uint8>),
            int Function(Pointer<Uint8>, int, int, int, int, int, int, Pointer<Uint8>)>('cc_crop_rgba'),
        extractPaletteJson = l.lookupFunction<S Function(Pointer<Uint8>, Int32, Int32, Int32), S Function(Pointer<Uint8>, int, int, int)>('cc_extract_palette_json');

  final S Function() lastError;
  final void Function(S) stringFree;
  final S Function() fontsCatalogJson;
  final int Function(S, int, Pointer<Uint8>, int) fontsRegisterBytes;
  final int Function() textBackend;
  final H Function(int) documentNew;
  final H Function(S) documentFromJson;
  final S Function(H) documentToJson;
  final void Function(H) documentFree;
  final int Function(H) documentRevision;
  final int Function(H, S, S) documentSet;
  final void Function(H) documentBeginGroup;
  final void Function(H) documentEndGroup;
  final int Function(H) documentCanUndo;
  final int Function(H) documentCanRedo;
  final int Function(H) documentUndo;
  final int Function(H) documentRedo;
  final int Function(H, S) documentApplyTemplate;
  final S Function(H, S) documentMakeTemplate;
  final S Function(H) layoutJson;
  final S Function(H, S) retargetJson;
  final S Function(H, double, double, double, double) snapCaptionJson;
  final H Function(int) rendererNew;
  final void Function(H) rendererFree;
  final int Function(H, S, S) rendererSetAsset;
  final int Function(H, H, int, int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Uint32>) renderPreviewRgba;
  final int Function(H, H, int, int, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Uint32>) renderLayersRgba;
  final int Function(H, H, int, int) previewRequest;
  final int Function(H, int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint64>, Pointer<Double>) previewCopy;
  final H Function(S) storeOpen;
  final S Function(H) storeListDesigns;
  final S Function(H, S) storeGetDesign;
  final int Function(H, S) storePutDesign;
  final int Function(H, S) storeDeleteDesign;
  final int Function(H, S) storeDeleteTemplate;
  final S Function(H, S) storeListTemplates;
  final int Function(H, S) storePutTemplate;
  final int Function(H, S, S, S) storeRegisterAsset;
  final int Function(H, S, S) storeSetPref;
  final S Function(H, S) storeGetPref;
  final int Function(Pointer<Uint8>, int, int, int, int, int, int, Pointer<Uint8>) cropRgba;
  final S Function(Pointer<Uint8>, int, int, int) extractPaletteJson;
}
