import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../post_importer.dart';
import 'pro_widgets.dart';
import 'theme.dart';

/// What the Import from Link / Blog sheet hands back.
class PostImportResult {
  const PostImportResult({required this.title, required this.creditText, this.creditUrl = '', this.showCredit = true, this.prefix = 'Source', this.imagePath});
  final String title, creditText, creditUrl, prefix;
  final bool showCredit;
  final String? imagePath;
  Map<String, Object> get creditJsonValue => creditJson(text: creditText, url: creditUrl, show: showCredit, prefix: prefix);
}

Future<String> postImageOutPath() async {
  final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/assets')..createSync(recursive: true);
  return '${dir.path}/post_${DateTime.now().millisecondsSinceEpoch}.img';
}

/// Opens the Import from Link / Blog sheet. [initial] pre-fills (and auto-fetches) a shared link or text.
Future<PostImportResult?> showPostImportSheet(BuildContext context, {String initial = '', bool applyToCurrent = false, Future<PostMetadata> Function(String raw)? importer, Future<String?> Function(String url)? imageDownloader}) {
  return Navigator.of(context).push<PostImportResult>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => PostImportSheet(initial: initial, applyToCurrent: applyToCurrent, importer: importer, imageDownloader: imageDownloader),
  ));
}

class PostImportSheet extends StatefulWidget {
  const PostImportSheet({super.key, this.initial = '', this.applyToCurrent = false, this.importer, this.imageDownloader});
  final String initial;
  final bool applyToCurrent;
  final Future<PostMetadata> Function(String raw)? importer;
  final Future<String?> Function(String url)? imageDownloader;
  @override
  State<PostImportSheet> createState() => _PostImportSheetState();
}

class _PostImportSheetState extends State<PostImportSheet> {
  final _url = TextEditingController();
  final _title = TextEditingController();
  final _credit = TextEditingController();
  PostMetadata? _md;
  String _prefix = 'Source';
  bool _show = true, _useImage = true, _busy = false;
  String? _imagePath;

  @override
  void initState() {
    super.initState();
    if (widget.initial.trim().isNotEmpty) {
      _url.text = widget.initial.trim();
      WidgetsBinding.instance.addPostFrameCallback((_) => _fetch());
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _title.dispose();
    _credit.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    if (_url.text.trim().isEmpty || _busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _imagePath = null;
    });
    final md = await (widget.importer ?? importPost)(_url.text);
    String? img;
    if (md.imageUrl != null) {
      try {
        img = await (widget.imageDownloader ?? (u) async => downloadImage(u, await postImageOutPath()))(md.imageUrl!);
      } on Object {
        img = null; // never fail the title + credit import because of the image
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _md = md;
      _imagePath = img;
      _title.text = md.title;
      _credit.text = md.sourceDomain.isEmpty && md.siteName.isEmpty ? '' : md.creditLine(prefix: _prefix);
    });
  }

  void _setPrefix(String p) => setState(() {
        _prefix = p;
        _credit.text = switchCreditPrefix(_credit.text, p);
      });

  void _done() {
    final md = _md;
    Navigator.pop(
      context,
      PostImportResult(
        title: _title.text.trim(),
        creditText: _credit.text.trim(),
        creditUrl: md?.sourceUrl ?? '',
        showCredit: _show,
        prefix: _prefix,
        imagePath: _useImage ? _imagePath : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final md = _md;
    return Scaffold(
      backgroundColor: Pro.bg,
      appBar: AppBar(backgroundColor: Pro.bg, title: const Text('Import from Link / Blog', style: Pro.heading)),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        TextField(
          key: const ValueKey('post-url'),
          controller: _url,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: 'Blog, news or social post link',
            hintText: 'https://...',
            suffixIcon: IconButton(
              key: const ValueKey('post-paste'),
              tooltip: 'Paste',
              icon: const Icon(Icons.content_paste_rounded),
              onPressed: () async {
                final d = await Clipboard.getData(Clipboard.kTextPlain);
                if (d?.text != null) {
                  setState(() => _url.text = d!.text!.trim());
                  await _fetch();
                }
              },
            ),
          ),
          onSubmitted: (_) => _fetch(),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const ValueKey('post-fetch'),
          onPressed: _busy ? null : _fetch,
          icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.travel_explore_rounded, size: 18),
          label: Text(_busy ? 'Fetching title & credit...' : 'Fetch title & credit'),
        ),
        if (md?.error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(md!.error!, key: const ValueKey('post-error'), style: Pro.caption.copyWith(color: const Color(0xFFFFB020)))),
        if (md != null) ...[
          const SizedBox(height: 20),
          TextField(key: const ValueKey('post-title'), controller: _title, minLines: 1, maxLines: 4, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Title (headline)')),
          const SizedBox(height: 14),
          TextField(key: const ValueKey('post-credit'), controller: _credit, maxLength: 160, decoration: const InputDecoration(labelText: 'Source credit', counterText: '')),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final p in creditPrefixes) ProPill(key: ValueKey('post-prefix-$p'), label: '$p:', on: _prefix == p, onTap: () => _setPrefix(p)),
          ]),
          SwitchListTile(key: const ValueKey('post-show-credit'), contentPadding: EdgeInsets.zero, title: const Text('Show credit on the card', style: Pro.body), value: _show, onChanged: (v) => setState(() => _show = v)),
          if (md.sourceDomain.isNotEmpty) Text('From ${md.sourceDomain}${md.author.isNotEmpty ? ' · by ${md.author}' : ''}', style: Pro.caption),
          if (_imagePath != null) ...[
            const SizedBox(height: 14),
            ClipRRect(borderRadius: Pro.r12, child: Image.file(File(_imagePath!), key: const ValueKey('post-image'), height: 180, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox.shrink())),
            SwitchListTile(key: const ValueKey('post-use-image'), contentPadding: EdgeInsets.zero, title: const Text('Use featured image as the photo', style: Pro.body), subtitle: const Text('Off: pick your own photo or video', style: Pro.caption), value: _useImage, onChanged: (v) => setState(() => _useImage = v)),
          ] else
            const Padding(padding: EdgeInsets.only(top: 8), child: Text('No featured image found. You can pick your own photo next.', style: Pro.caption)),
          const SizedBox(height: 18),
          FilledButton.icon(
            key: const ValueKey('post-create'),
            onPressed: _done,
            icon: Icon(widget.applyToCurrent ? Icons.check_rounded : Icons.add_photo_alternate_outlined, size: 18),
            label: Text(widget.applyToCurrent ? 'Apply to Current Project' : 'Create Photo Card'),
          ),
        ],
      ]),
    );
  }
}
