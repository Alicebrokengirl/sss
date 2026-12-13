import 'package:flutter/widgets.dart';

extension InterfaceLanguage on BuildContext {
  bool get english => Localizations.localeOf(this).languageCode == 'en';
  String tr(String uk, String en) => english ? en : uk;
  String place(String name) => english ? englishPlace(name) : name;
}

String englishPlace(String name) {
  const names = {
    'Маяки': 'Maiaky',
    'Наталине': 'Natalyne',
    'Будь-де в Україні': 'Anywhere in Ukraine',
    'Зупинка А': 'Stop A',
    'Зупинка Б': 'Stop B',
    'Зупинка В': 'Stop C',
    'Київ': 'Kyiv',
    'Львів': 'Lviv',
    'Луцьк': 'Lutsk',
    'Ужгород': 'Uzhhorod',
    'Рівне': 'Rivne',
    'Тернопіль': 'Ternopil',
    'Івано-Франківськ': 'Ivano-Frankivsk',
    'Чернівці': 'Chernivtsi',
    'Хмельницький': 'Khmelnytskyi',
    'Житомир': 'Zhytomyr',
    'Вінниця': 'Vinnytsia',
    'Чернігів': 'Chernihiv',
    'Суми': 'Sumy',
    'Черкаси': 'Cherkasy',
    'Кропивницький': 'Kropyvnytskyi',
    'Полтава': 'Poltava',
    'Харків': 'Kharkiv',
    'Дніпро': 'Dnipro',
    'Запоріжжя': 'Zaporizhzhia',
    'Донецьк': 'Donetsk',
    'Луганськ': 'Luhansk',
    'Одеса': 'Odesa',
    'Миколаїв': 'Mykolaiv',
    'Херсон': 'Kherson',
    'Сімферополь': 'Simferopol',
    'Севастополь': 'Sevastopol',
  };
  return names[name] ??
      name
          .replaceFirst('Ділянка ', 'Segment ')
          .replaceFirst('Пункт прийому', 'Reception point');
}
