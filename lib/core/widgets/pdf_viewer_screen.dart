// dart format width=100
import 'package:flutter/material.dart';
import 'package:flutter_pdfview/flutter_pdfview.dart';

/// In-app PDF viewer for ticket/report attachments.
///
/// A PDF used to leave the app through `open_filex`, which reads as "download it first" even when
/// the file is already cached. This keeps the reader inside TaskTap and shows the attachment
/// straight away. `viewerBuilder` is a test seam: widget tests cannot mount the native PDF view.
class PdfViewerScreen extends StatefulWidget {
  const PdfViewerScreen({
    super.key,
    required this.filePath,
    required this.title,
    this.viewerBuilder,
  });

  final String filePath;
  final String title;
  final Widget Function(String filePath)? viewerBuilder;

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen> {
  PDFViewController? _controller;
  bool _loaded = false;
  String? _error;

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final viewerBuilder = widget.viewerBuilder;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: viewerBuilder != null
          ? viewerBuilder(widget.filePath)
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Impossibile aprire il PDF.\n$_error',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : Stack(
              children: [
                PDFView(
                  filePath: widget.filePath,
                  autoSpacing: true,
                  pageFling: true,
                  enableSwipe: true,
                  swipeHorizontal: false,
                  nightMode: false,
                  fitPolicy: FitPolicy.WIDTH,
                  onViewCreated: (controller) => _controller = controller,
                  onRender: (_) => setState(() => _loaded = true),
                  onError: (error) => setState(() => _error = error.toString()),
                ),
                if (!_loaded)
                  const Positioned.fill(
                    child: ColoredBox(
                      color: Colors.white,
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  ),
              ],
            ),
    );
  }
}
