// coverage:ignore-file
// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'page.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

T _$identity<T>(T value) => value;

final _privateConstructorUsedError = UnsupportedError(
    'It seems like you constructed your class using `MyClass._()`. This constructor is only meant to be used by freezed and you are not supposed to need it nor use it.\nPlease check the documentation here for more information: https://github.com/rrousselGit/freezed#adding-getters-and-methods-to-our-models');

Page _$PageFromJson(Map<String, dynamic> json) {
  return _Page.fromJson(json);
}

/// @nodoc
mixin _$Page {
  String get id => throw _privateConstructorUsedError;
  String? get parentPageId => throw _privateConstructorUsedError;
  String get title => throw _privateConstructorUsedError;
  String? get icon => throw _privateConstructorUsedError;
  String? get coverImage => throw _privateConstructorUsedError;
  bool get isFavorite => throw _privateConstructorUsedError;
  bool get isArchived => throw _privateConstructorUsedError;
  bool get deleted => throw _privateConstructorUsedError;
  DateTime? get deletedAt => throw _privateConstructorUsedError;
  bool get isTemplate => throw _privateConstructorUsedError;
  String? get publishedSlug => throw _privateConstructorUsedError;
  String? get publishedUrl => throw _privateConstructorUsedError;
  DateTime? get publishedAt => throw _privateConstructorUsedError;
  int get version => throw _privateConstructorUsedError;
  DateTime get createdAt => throw _privateConstructorUsedError;
  DateTime get updatedAt => throw _privateConstructorUsedError;

  /// Serializes this Page to a JSON map.
  Map<String, dynamic> toJson() => throw _privateConstructorUsedError;

  /// Create a copy of Page
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  $PageCopyWith<Page> get copyWith => throw _privateConstructorUsedError;
}

/// @nodoc
abstract class $PageCopyWith<$Res> {
  factory $PageCopyWith(Page value, $Res Function(Page) then) =
      _$PageCopyWithImpl<$Res, Page>;
  @useResult
  $Res call(
      {String id,
      String? parentPageId,
      String title,
      String? icon,
      String? coverImage,
      bool isFavorite,
      bool isArchived,
      bool deleted,
      DateTime? deletedAt,
      bool isTemplate,
      String? publishedSlug,
      String? publishedUrl,
      DateTime? publishedAt,
      int version,
      DateTime createdAt,
      DateTime updatedAt});
}

/// @nodoc
class _$PageCopyWithImpl<$Res, $Val extends Page>
    implements $PageCopyWith<$Res> {
  _$PageCopyWithImpl(this._value, this._then);

  // ignore: unused_field
  final $Val _value;
  // ignore: unused_field
  final $Res Function($Val) _then;

  /// Create a copy of Page
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({
    Object? id = null,
    Object? parentPageId = freezed,
    Object? title = null,
    Object? icon = freezed,
    Object? coverImage = freezed,
    Object? isFavorite = null,
    Object? isArchived = null,
    Object? deleted = null,
    Object? deletedAt = freezed,
    Object? isTemplate = null,
    Object? publishedSlug = freezed,
    Object? publishedUrl = freezed,
    Object? publishedAt = freezed,
    Object? version = null,
    Object? createdAt = null,
    Object? updatedAt = null,
  }) {
    return _then(_value.copyWith(
      id: null == id
          ? _value.id
          : id // ignore: cast_nullable_to_non_nullable
              as String,
      parentPageId: freezed == parentPageId
          ? _value.parentPageId
          : parentPageId // ignore: cast_nullable_to_non_nullable
              as String?,
      title: null == title
          ? _value.title
          : title // ignore: cast_nullable_to_non_nullable
              as String,
      icon: freezed == icon
          ? _value.icon
          : icon // ignore: cast_nullable_to_non_nullable
              as String?,
      coverImage: freezed == coverImage
          ? _value.coverImage
          : coverImage // ignore: cast_nullable_to_non_nullable
              as String?,
      isFavorite: null == isFavorite
          ? _value.isFavorite
          : isFavorite // ignore: cast_nullable_to_non_nullable
              as bool,
      isArchived: null == isArchived
          ? _value.isArchived
          : isArchived // ignore: cast_nullable_to_non_nullable
              as bool,
      deleted: null == deleted
          ? _value.deleted
          : deleted // ignore: cast_nullable_to_non_nullable
              as bool,
      deletedAt: freezed == deletedAt
          ? _value.deletedAt
          : deletedAt // ignore: cast_nullable_to_non_nullable
              as DateTime?,
      isTemplate: null == isTemplate
          ? _value.isTemplate
          : isTemplate // ignore: cast_nullable_to_non_nullable
              as bool,
      publishedSlug: freezed == publishedSlug
          ? _value.publishedSlug
          : publishedSlug // ignore: cast_nullable_to_non_nullable
              as String?,
      publishedUrl: freezed == publishedUrl
          ? _value.publishedUrl
          : publishedUrl // ignore: cast_nullable_to_non_nullable
              as String?,
      publishedAt: freezed == publishedAt
          ? _value.publishedAt
          : publishedAt // ignore: cast_nullable_to_non_nullable
              as DateTime?,
      version: null == version
          ? _value.version
          : version // ignore: cast_nullable_to_non_nullable
              as int,
      createdAt: null == createdAt
          ? _value.createdAt
          : createdAt // ignore: cast_nullable_to_non_nullable
              as DateTime,
      updatedAt: null == updatedAt
          ? _value.updatedAt
          : updatedAt // ignore: cast_nullable_to_non_nullable
              as DateTime,
    ) as $Val);
  }
}

/// @nodoc
abstract class _$$PageImplCopyWith<$Res> implements $PageCopyWith<$Res> {
  factory _$$PageImplCopyWith(
          _$PageImpl value, $Res Function(_$PageImpl) then) =
      __$$PageImplCopyWithImpl<$Res>;
  @override
  @useResult
  $Res call(
      {String id,
      String? parentPageId,
      String title,
      String? icon,
      String? coverImage,
      bool isFavorite,
      bool isArchived,
      bool deleted,
      DateTime? deletedAt,
      bool isTemplate,
      String? publishedSlug,
      String? publishedUrl,
      DateTime? publishedAt,
      int version,
      DateTime createdAt,
      DateTime updatedAt});
}

/// @nodoc
class __$$PageImplCopyWithImpl<$Res>
    extends _$PageCopyWithImpl<$Res, _$PageImpl>
    implements _$$PageImplCopyWith<$Res> {
  __$$PageImplCopyWithImpl(_$PageImpl _value, $Res Function(_$PageImpl) _then)
      : super(_value, _then);

  /// Create a copy of Page
  /// with the given fields replaced by the non-null parameter values.
  @pragma('vm:prefer-inline')
  @override
  $Res call({
    Object? id = null,
    Object? parentPageId = freezed,
    Object? title = null,
    Object? icon = freezed,
    Object? coverImage = freezed,
    Object? isFavorite = null,
    Object? isArchived = null,
    Object? deleted = null,
    Object? deletedAt = freezed,
    Object? isTemplate = null,
    Object? publishedSlug = freezed,
    Object? publishedUrl = freezed,
    Object? publishedAt = freezed,
    Object? version = null,
    Object? createdAt = null,
    Object? updatedAt = null,
  }) {
    return _then(_$PageImpl(
      id: null == id
          ? _value.id
          : id // ignore: cast_nullable_to_non_nullable
              as String,
      parentPageId: freezed == parentPageId
          ? _value.parentPageId
          : parentPageId // ignore: cast_nullable_to_non_nullable
              as String?,
      title: null == title
          ? _value.title
          : title // ignore: cast_nullable_to_non_nullable
              as String,
      icon: freezed == icon
          ? _value.icon
          : icon // ignore: cast_nullable_to_non_nullable
              as String?,
      coverImage: freezed == coverImage
          ? _value.coverImage
          : coverImage // ignore: cast_nullable_to_non_nullable
              as String?,
      isFavorite: null == isFavorite
          ? _value.isFavorite
          : isFavorite // ignore: cast_nullable_to_non_nullable
              as bool,
      isArchived: null == isArchived
          ? _value.isArchived
          : isArchived // ignore: cast_nullable_to_non_nullable
              as bool,
      deleted: null == deleted
          ? _value.deleted
          : deleted // ignore: cast_nullable_to_non_nullable
              as bool,
      deletedAt: freezed == deletedAt
          ? _value.deletedAt
          : deletedAt // ignore: cast_nullable_to_non_nullable
              as DateTime?,
      isTemplate: null == isTemplate
          ? _value.isTemplate
          : isTemplate // ignore: cast_nullable_to_non_nullable
              as bool,
      publishedSlug: freezed == publishedSlug
          ? _value.publishedSlug
          : publishedSlug // ignore: cast_nullable_to_non_nullable
              as String?,
      publishedUrl: freezed == publishedUrl
          ? _value.publishedUrl
          : publishedUrl // ignore: cast_nullable_to_non_nullable
              as String?,
      publishedAt: freezed == publishedAt
          ? _value.publishedAt
          : publishedAt // ignore: cast_nullable_to_non_nullable
              as DateTime?,
      version: null == version
          ? _value.version
          : version // ignore: cast_nullable_to_non_nullable
              as int,
      createdAt: null == createdAt
          ? _value.createdAt
          : createdAt // ignore: cast_nullable_to_non_nullable
              as DateTime,
      updatedAt: null == updatedAt
          ? _value.updatedAt
          : updatedAt // ignore: cast_nullable_to_non_nullable
              as DateTime,
    ));
  }
}

/// @nodoc
@JsonSerializable()
class _$PageImpl implements _Page {
  const _$PageImpl(
      {required this.id,
      this.parentPageId,
      required this.title,
      this.icon,
      this.coverImage,
      this.isFavorite = false,
      this.isArchived = false,
      this.deleted = false,
      this.deletedAt,
      this.isTemplate = false,
      this.publishedSlug,
      this.publishedUrl,
      this.publishedAt,
      this.version = 1,
      required this.createdAt,
      required this.updatedAt});

  factory _$PageImpl.fromJson(Map<String, dynamic> json) =>
      _$$PageImplFromJson(json);

  @override
  final String id;
  @override
  final String? parentPageId;
  @override
  final String title;
  @override
  final String? icon;
  @override
  final String? coverImage;
  @override
  @JsonKey()
  final bool isFavorite;
  @override
  @JsonKey()
  final bool isArchived;
  @override
  @JsonKey()
  final bool deleted;
  @override
  final DateTime? deletedAt;
  @override
  @JsonKey()
  final bool isTemplate;
  @override
  final String? publishedSlug;
  @override
  final String? publishedUrl;
  @override
  final DateTime? publishedAt;
  @override
  @JsonKey()
  final int version;
  @override
  final DateTime createdAt;
  @override
  final DateTime updatedAt;

  @override
  String toString() {
    return 'Page(id: $id, parentPageId: $parentPageId, title: $title, icon: $icon, coverImage: $coverImage, isFavorite: $isFavorite, isArchived: $isArchived, deleted: $deleted, deletedAt: $deletedAt, isTemplate: $isTemplate, publishedSlug: $publishedSlug, publishedUrl: $publishedUrl, publishedAt: $publishedAt, version: $version, createdAt: $createdAt, updatedAt: $updatedAt)';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other.runtimeType == runtimeType &&
            other is _$PageImpl &&
            (identical(other.id, id) || other.id == id) &&
            (identical(other.parentPageId, parentPageId) ||
                other.parentPageId == parentPageId) &&
            (identical(other.title, title) || other.title == title) &&
            (identical(other.icon, icon) || other.icon == icon) &&
            (identical(other.coverImage, coverImage) ||
                other.coverImage == coverImage) &&
            (identical(other.isFavorite, isFavorite) ||
                other.isFavorite == isFavorite) &&
            (identical(other.isArchived, isArchived) ||
                other.isArchived == isArchived) &&
            (identical(other.deleted, deleted) || other.deleted == deleted) &&
            (identical(other.deletedAt, deletedAt) ||
                other.deletedAt == deletedAt) &&
            (identical(other.isTemplate, isTemplate) ||
                other.isTemplate == isTemplate) &&
            (identical(other.publishedSlug, publishedSlug) ||
                other.publishedSlug == publishedSlug) &&
            (identical(other.publishedUrl, publishedUrl) ||
                other.publishedUrl == publishedUrl) &&
            (identical(other.publishedAt, publishedAt) ||
                other.publishedAt == publishedAt) &&
            (identical(other.version, version) || other.version == version) &&
            (identical(other.createdAt, createdAt) ||
                other.createdAt == createdAt) &&
            (identical(other.updatedAt, updatedAt) ||
                other.updatedAt == updatedAt));
  }

  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  int get hashCode => Object.hash(
      runtimeType,
      id,
      parentPageId,
      title,
      icon,
      coverImage,
      isFavorite,
      isArchived,
      deleted,
      deletedAt,
      isTemplate,
      publishedSlug,
      publishedUrl,
      publishedAt,
      version,
      createdAt,
      updatedAt);

  /// Create a copy of Page
  /// with the given fields replaced by the non-null parameter values.
  @JsonKey(includeFromJson: false, includeToJson: false)
  @override
  @pragma('vm:prefer-inline')
  _$$PageImplCopyWith<_$PageImpl> get copyWith =>
      __$$PageImplCopyWithImpl<_$PageImpl>(this, _$identity);

  @override
  Map<String, dynamic> toJson() {
    return _$$PageImplToJson(
      this,
    );
  }
}

abstract class _Page implements Page {
  const factory _Page(
      {required final String id,
      final String? parentPageId,
      required final String title,
      final String? icon,
      final String? coverImage,
      final bool isFavorite,
      final bool isArchived,
      final bool deleted,
      final DateTime? deletedAt,
      final bool isTemplate,
      final String? publishedSlug,
      final String? publishedUrl,
      final DateTime? publishedAt,
      final int version,
      required final DateTime createdAt,
      required final DateTime updatedAt}) = _$PageImpl;

  factory _Page.fromJson(Map<String, dynamic> json) = _$PageImpl.fromJson;

  @override
  String get id;
  @override
  String? get parentPageId;
  @override
  String get title;
  @override
  String? get icon;
  @override
  String? get coverImage;
  @override
  bool get isFavorite;
  @override
  bool get isArchived;
  @override
  bool get deleted;
  @override
  DateTime? get deletedAt;
  @override
  bool get isTemplate;
  @override
  String? get publishedSlug;
  @override
  String? get publishedUrl;
  @override
  DateTime? get publishedAt;
  @override
  int get version;
  @override
  DateTime get createdAt;
  @override
  DateTime get updatedAt;

  /// Create a copy of Page
  /// with the given fields replaced by the non-null parameter values.
  @override
  @JsonKey(includeFromJson: false, includeToJson: false)
  _$$PageImplCopyWith<_$PageImpl> get copyWith =>
      throw _privateConstructorUsedError;
}
