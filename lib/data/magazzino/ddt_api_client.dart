// dart format width=100
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/time/business_time.dart' show formatDateOnly;
import '../api/dio_client.dart';
import '../api/json_parse.dart';

/// DDT d'ingresso (supplier delivery notes) — EPIC 25 D-1 contract.
///
/// Shapes mirror `DdtIngressiController` on the backend exactly (camelCase): the upload returns
/// `DdtIngressoDto` (201 created / 200 idempotent replay); the list returns
/// `PaginatedResult<DdtIngressoListItemDto>` (`items`, `page`, `pageSize`, `totalItems`,
/// `totalPages`); the detail returns `DdtIngressoDto`.
const String kDdtStatoCaricato = 'Caricato';
const String kDdtStatoInElaborazione = 'InElaborazione';
const String kDdtStatoDaRivedere = 'DaRivedere';
const String kDdtStatoConfermato = 'Confermato';
const String kDdtStatoScartato = 'Scartato';
const String kDdtStatoErroreElaborazione = 'ErroreElaborazione';

/// Backend caps enforced client-side too, so a picked page is refused before it ever sits in the
/// offline queue (same reasoning as kMaxTicketAttachmentBytes).
const int kDdtMaxFiles = 10;
const int kDdtMaxFileBytes = 10 * 1024 * 1024;
const int kDdtMaxTotalBytes = 30 * 1024 * 1024;

/// Content types the backend's `DdtFileSniffer` accepts; the bytes must match the declared type.
const Set<String> kDdtAllowedContentTypes = {
  'image/jpeg',
  'image/png',
  'image/webp',
  'image/heic',
  'application/pdf',
};

DateTime? _parseUtc(Object? value) {
  if (value is! String || value.isEmpty) return null;
  return DateTime.tryParse(value)?.toUtc();
}

String _formatCivilDate(DateTime date) => formatDateOnly(date) ?? '';

class DdtAllegatoDto {
  const DdtAllegatoDto({
    required this.id,
    required this.numero,
    required this.fileName,
    required this.contentType,
    required this.sizeBytes,
    required this.sha256,
  });

  final String id;
  final int numero;
  final String fileName;
  final String contentType;
  final int sizeBytes;
  final String sha256;

  factory DdtAllegatoDto.fromJson(Map<String, dynamic> json) => DdtAllegatoDto(
    id: json['id'] as String? ?? '',
    numero: asIntOr0(json['numero']),
    fileName: json['fileName'] as String? ?? '',
    contentType: json['contentType'] as String? ?? '',
    sizeBytes: asIntOr0(json['sizeBytes']),
    sha256: json['sha256'] as String? ?? '',
  );
}

class DdtRigaDto {
  const DdtRigaDto({
    required this.id,
    required this.numero,
    this.codiceEstratto,
    this.descrizioneEstratta,
    this.quantitaEstratta,
    this.unitaEstratta,
    this.codiceConfermato,
    this.descrizioneConfermata,
    this.quantitaConfermata,
    this.unitaConfermata,
    this.materialePropostoId,
    this.materialeConfermatoId,
    this.confidenzaCodice,
    this.confidenzaDescrizione,
    this.confidenzaQuantita,
    this.confidenzaUnita,
    this.dubbio = false,
  });

  final String id;
  final int numero;
  final String? codiceEstratto;
  final String? descrizioneEstratta;
  final double? quantitaEstratta;
  final String? unitaEstratta;
  final String? codiceConfermato;
  final String? descrizioneConfermata;
  final double? quantitaConfermata;
  final String? unitaConfermata;
  final String? materialePropostoId;
  final String? materialeConfermatoId;
  final double? confidenzaCodice;
  final double? confidenzaDescrizione;
  final double? confidenzaQuantita;
  final double? confidenzaUnita;
  final bool dubbio;

  factory DdtRigaDto.fromJson(Map<String, dynamic> json) => DdtRigaDto(
    id: json['id'] as String? ?? '',
    numero: asIntOr0(json['numero']),
    codiceEstratto: json['codiceEstratto'] as String?,
    descrizioneEstratta: json['descrizioneEstratta'] as String?,
    quantitaEstratta: asDouble(json['quantitaEstratta']),
    unitaEstratta: json['unitaEstratta'] as String?,
    codiceConfermato: json['codiceConfermato'] as String?,
    descrizioneConfermata: json['descrizioneConfermata'] as String?,
    quantitaConfermata: asDouble(json['quantitaConfermata']),
    unitaConfermata: json['unitaConfermata'] as String?,
    materialePropostoId: json['materialePropostoId'] as String?,
    materialeConfermatoId: json['materialeConfermatoId'] as String?,
    confidenzaCodice: asDouble(json['confidenzaCodice']),
    confidenzaDescrizione: asDouble(json['confidenzaDescrizione']),
    confidenzaQuantita: asDouble(json['confidenzaQuantita']),
    confidenzaUnita: asDouble(json['confidenzaUnita']),
    dubbio: json['dubbio'] as bool? ?? false,
  );
}

class DdtIngressoDto {
  const DdtIngressoDto({
    required this.id,
    required this.stato,
    required this.magazzinoId,
    required this.clientId,
    required this.createdBy,
    required this.createdAt,
    this.fornitoreId,
    this.numeroDocumento,
    this.dataDocumento,
    this.ordineFornitoreId,
    this.ricezioneMerceId,
    this.modelloProvider,
    this.modelloNome,
    this.erroreCodice,
    this.motivoScarto,
    this.scartatoIl,
    this.allegati = const [],
    this.righe = const [],
  });

  final String id;
  final String stato;
  final String? fornitoreId;
  final String? numeroDocumento;

  /// Civil date (`yyyy-MM-dd`) as the backend sends `DateOnly?`.
  final String? dataDocumento;
  final String? ordineFornitoreId;
  final String magazzinoId;
  final String clientId;
  final String? ricezioneMerceId;
  final String? modelloProvider;
  final String? modelloNome;
  final String? erroreCodice;
  final String? motivoScarto;
  final DateTime? scartatoIl;
  final String createdBy;
  final DateTime createdAt;
  final List<DdtAllegatoDto> allegati;
  final List<DdtRigaDto> righe;

  bool get isProcessing => stato == kDdtStatoCaricato || stato == kDdtStatoInElaborazione;

  factory DdtIngressoDto.fromJson(Map<String, dynamic> json) => DdtIngressoDto(
    id: json['id'] as String? ?? '',
    stato: json['stato'] as String? ?? '',
    fornitoreId: json['fornitoreId'] as String?,
    numeroDocumento: json['numeroDocumento'] as String?,
    dataDocumento: json['dataDocumento'] as String?,
    ordineFornitoreId: json['ordineFornitoreId'] as String?,
    magazzinoId: json['magazzinoId'] as String? ?? '',
    clientId: json['clientId'] as String? ?? '',
    ricezioneMerceId: json['ricezioneMerceId'] as String?,
    modelloProvider: json['modelloProvider'] as String?,
    modelloNome: json['modelloNome'] as String?,
    erroreCodice: json['erroreCodice'] as String?,
    motivoScarto: json['motivoScarto'] as String?,
    scartatoIl: _parseUtc(json['scartatoIl']),
    createdBy: json['createdBy'] as String? ?? '',
    createdAt:
        _parseUtc(json['createdAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    allegati: ((json['allegati'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(DdtAllegatoDto.fromJson)
        .toList(growable: false),
    righe: ((json['righe'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(DdtRigaDto.fromJson)
        .toList(growable: false),
  );
}

class DdtIngressoListItemDto {
  const DdtIngressoListItemDto({
    required this.id,
    required this.stato,
    required this.magazzinoId,
    required this.pagine,
    required this.createdBy,
    required this.createdAt,
    this.fornitoreId,
    this.numeroDocumento,
    this.dataDocumento,
  });

  final String id;
  final String stato;
  final String? fornitoreId;
  final String? numeroDocumento;
  final String? dataDocumento;
  final String magazzinoId;
  final int pagine;
  final String createdBy;
  final DateTime createdAt;

  bool get isProcessing => stato == kDdtStatoCaricato || stato == kDdtStatoInElaborazione;

  factory DdtIngressoListItemDto.fromJson(Map<String, dynamic> json) => DdtIngressoListItemDto(
    id: json['id'] as String? ?? '',
    stato: json['stato'] as String? ?? '',
    fornitoreId: json['fornitoreId'] as String?,
    numeroDocumento: json['numeroDocumento'] as String?,
    dataDocumento: json['dataDocumento'] as String?,
    magazzinoId: json['magazzinoId'] as String? ?? '',
    pagine: asIntOr0(json['pagine']),
    createdBy: json['createdBy'] as String? ?? '',
    createdAt:
        _parseUtc(json['createdAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
  );
}

/// The backend's `PaginatedResult<T>` envelope (`items`/`page`/`pageSize`/`totalItems`/
/// `totalPages`), distinct from the `/api/app/*` Italian-keyed envelope in magazzino_api_client.
class DdtListPage {
  const DdtListPage({
    required this.items,
    required this.page,
    required this.pageSize,
    required this.totalItems,
    required this.totalPages,
  });

  final List<DdtIngressoListItemDto> items;
  final int page;
  final int pageSize;
  final int totalItems;
  final int totalPages;

  bool get hasMore => page < totalPages;

  factory DdtListPage.fromJson(Map<String, dynamic> json) => DdtListPage(
    items: ((json['items'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(DdtIngressoListItemDto.fromJson)
        .toList(growable: false),
    page: asIntOr0(json['page']),
    pageSize: asIntOr0(json['pageSize']),
    totalItems: asIntOr0(json['totalItems']),
    totalPages: asIntOr0(json['totalPages']),
  );
}

/// A supplier in the registry (`GET /api/fornitori`) — only the two fields the DDT form needs.
class DdtFornitoreDto {
  const DdtFornitoreDto({required this.id, required this.ragioneSociale});

  final String id;
  final String ragioneSociale;

  factory DdtFornitoreDto.fromJson(Map<String, dynamic> json) => DdtFornitoreDto(
    id: json['id'] as String? ?? '',
    ragioneSociale: json['ragioneSociale'] as String? ?? '',
  );
}

/// An incoming purchase order still awaiting goods (`GET /api/ddt-ingressi/ordini-aperti`).
/// The contract carries no prices, totals or lines, and neither does this device's cache.
class DdtOrdineApertoDto {
  const DdtOrdineApertoDto({
    required this.id,
    required this.numero,
    required this.fornitoreId,
    required this.fornitore,
    this.dataOrdine,
    this.dataConsegnaPrevista,
    this.magazzinoDestinazioneId,
  });

  final String id;
  final String numero;
  final String fornitoreId;

  /// Supplier name (`ragioneSociale`).
  final String fornitore;

  /// Civil dates (`yyyy-MM-dd`) as the backend sends `DateOnly`.
  final String? dataOrdine;
  final String? dataConsegnaPrevista;
  final String? magazzinoDestinazioneId;

  factory DdtOrdineApertoDto.fromJson(Map<String, dynamic> json) => DdtOrdineApertoDto(
    id: json['id'] as String? ?? '',
    numero: json['numero'] as String? ?? '',
    fornitoreId: json['fornitoreId'] as String? ?? '',
    fornitore: json['fornitore'] as String? ?? '',
    dataOrdine: json['dataOrdine'] as String?,
    dataConsegnaPrevista: json['dataConsegnaPrevista'] as String?,
    magazzinoDestinazioneId: json['magazzinoDestinazioneId'] as String?,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'numero': numero,
    'fornitoreId': fornitoreId,
    'fornitore': fornitore,
    'dataOrdine': dataOrdine,
    'dataConsegnaPrevista': dataConsegnaPrevista,
    'magazzinoDestinazioneId': magazzinoDestinazioneId,
  };
}

/// The server's cap on `take` for the open-orders lookup.
const int kDdtOrdiniTake = 100;

/// A local page to upload: durable path plus the declared type/name the backend sniffs against.
class DdtUploadFile {
  const DdtUploadFile({
    required this.localPath,
    required this.fileName,
    required this.contentType,
  });

  final String localPath;
  final String fileName;
  final String contentType;
}

class DdtApiClient {
  DdtApiClient(this._dio);

  final Dio _dio;

  /// POST /api/ddt-ingressi — multipart with `clientId`, `magazzinoId`, optional `fornitoreId`,
  /// `ordineFornitoreId`, `numeroDocumento`, `dataDocumento` (yyyy-MM-dd) and repeated `files`.
  ///
  /// Repeating the same [clientId] with the same content returns the same document (200); the
  /// same clientId with different content is a 409.
  Future<DdtIngressoDto> uploadDdt({
    required String clientId,
    required String magazzinoId,
    String? fornitoreId,
    String? ordineFornitoreId,
    String? numeroDocumento,
    DateTime? dataDocumento,
    required List<DdtUploadFile> files,
  }) async {
    final form = FormData();
    void addField(String name, String value) => form.fields.add(MapEntry(name, value));

    addField('clientId', clientId);
    addField('magazzinoId', magazzinoId);
    if (fornitoreId != null && fornitoreId.isNotEmpty) addField('fornitoreId', fornitoreId);
    if (ordineFornitoreId != null && ordineFornitoreId.isNotEmpty) {
      addField('ordineFornitoreId', ordineFornitoreId);
    }
    if (numeroDocumento != null && numeroDocumento.isNotEmpty) {
      addField('numeroDocumento', numeroDocumento);
    }
    if (dataDocumento != null) addField('dataDocumento', _formatCivilDate(dataDocumento));

    for (final file in files) {
      form.files.add(
        MapEntry(
          'files',
          await MultipartFile.fromFile(
            file.localPath,
            filename: file.fileName,
            contentType: DioMediaType.parse(file.contentType),
          ),
        ),
      );
    }

    final response = await _dio.post<Map<String, dynamic>>(
      '/api/ddt-ingressi',
      data: form,
      options: Options(headers: {'Content-Type': 'multipart/form-data'}),
    );
    final data = response.data;
    if (data == null) throw StateError('Risposta vuota dal caricamento DDT');
    return DdtIngressoDto.fromJson(data);
  }

  /// GET /api/ddt-ingressi — list, newest first, optionally filtered by `stato`/`fornitoreId`/`q`.
  Future<DdtListPage> listDdt({
    String? stato,
    String? fornitoreId,
    String? q,
    int page = 1,
    int pageSize = 50,
  }) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/ddt-ingressi',
      queryParameters: {
        if (stato != null && stato.isNotEmpty) 'stato': stato,
        if (fornitoreId != null && fornitoreId.isNotEmpty) 'fornitoreId': fornitoreId,
        if (q != null && q.isNotEmpty) 'q': q,
        'page': page,
        'pageSize': pageSize,
      },
    );
    final data = response.data;
    if (data == null) throw StateError('Risposta vuota dalla lista DDT');
    return DdtListPage.fromJson(data);
  }

  /// GET /api/ddt-ingressi/{id} — full document with allegati and extracted righe.
  Future<DdtIngressoDto> getDdt(String id) async {
    final response = await _dio.get<Map<String, dynamic>>(
      '/api/ddt-ingressi/${Uri.encodeComponent(id)}',
    );
    final data = response.data;
    if (data == null) throw StateError('Risposta vuota dal DDT');
    return DdtIngressoDto.fromJson(data);
  }

  /// GET /api/ddt-ingressi/ordini-aperti — orders a DDT can be captured against; `q` matches the
  /// order number or the supplier. The response is a bare array.
  Future<List<DdtOrdineApertoDto>> getOrdiniAperti({String? q, int take = kDdtOrdiniTake}) async {
    final response = await _dio.get<List<dynamic>>(
      '/api/ddt-ingressi/ordini-aperti',
      queryParameters: {if (q != null && q.isNotEmpty) 'q': q, 'take': take},
    );
    final data = response.data;
    if (data == null) throw StateError('Risposta vuota dagli ordini aperti');
    return data
        .whereType<Map<String, dynamic>>()
        .map(DdtOrdineApertoDto.fromJson)
        .toList(growable: false);
  }

  /// GET /api/fornitori — active suppliers for the optional `fornitoreId` field.
  ///
  /// Requires `magazzino.supplier.read`; callers treat a failure as "picker unavailable" and let
  /// the DDT be submitted without a supplier rather than blocking the capture.
  Future<List<DdtFornitoreDto>> getFornitori({String? q, int pageSize = 100}) async {
    final response = await _dio.get<dynamic>(
      '/api/fornitori',
      queryParameters: {
        'isActive': true,
        if (q != null && q.isNotEmpty) 'q': q,
        'page': 1,
        'pageSize': pageSize,
      },
    );
    return pagedItems(response.data).map(DdtFornitoreDto.fromJson).toList(growable: false);
  }
}

final ddtApiClientProvider = Provider<DdtApiClient>((ref) {
  return DdtApiClient(ref.watch(dioProvider));
});
