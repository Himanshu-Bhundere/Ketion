import 'package:drift/drift.dart';

@DataClassName('Page')
class Pages extends Table {
  TextColumn get id => text()();
  TextColumn get parentPageId =>
      text().nullable().references(Pages, #id, onDelete: KeyAction.setNull)();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get icon => text().nullable()();
  TextColumn get coverImage => text().nullable()();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  BoolColumn get isTemplate => boolean().withDefault(const Constant(false))();
  TextColumn get publishedSlug => text().nullable()();
  TextColumn get publishedUrl => text().nullable()();
  DateTimeColumn get publishedAt => dateTime().nullable()();
  IntColumn get version => integer().withDefault(const Constant(1))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}
