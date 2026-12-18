// From app, run dart --packages=.dart_tool/package_config.json
// ../tool/sources/check_ports.dart. Pass --live to request public pages.
import 'dart:convert';
import 'dart:io';

import '../../app/lib/features/sources/data/html_catalog.dart';
import '../../app/lib/features/sources/data/source_codec.dart';
import '../../app/lib/features/sources/data/source_http.dart';
import '../../app/lib/features/sources/domain/source.dart';

const _blobs = {
  'sources/ar/novltime/build.gradle.kts':
      'c311b6d67a54b88bb7119410fb3741cdb3cc73a4',
  'sources/ar/novltime/main/src/ireader/novltime/NovelTime.kt':
      '1d41c44c61293c4a4383f39d16a860cb411c66c4',
  'sources/ar/galaxynovels/build.gradle.kts':
      'dbd833136aba280513c0bd19f4a4f833570fa36e',
  'sources/ar/galaxynovels/main/src/ireader/galaxynovels/GalaxyNovels.kt':
      'c4a4600a95f34624777c2f41eff63e2443da7ed9',
  'sources/ar/mtlarabic/build.gradle.kts':
      '7fa987576531eee648b7c9b48835bf990d4ff8ba',
  'sources/ar/mtlarabic/main/src/ireader/mtlarabic/MtlArabic.kt':
      '86f96fa24baccbd9e5673bc31254cb1ae4af26cd',
  'sources/ar/kolnovel/build.gradle.kts':
      'c2ae267e59ce83794247acf8a3db463b9816f523',
  'sources/ar/kolnovel/main/src/ireader/kolnovel/KolNovel.kt':
      '158d94bd20cd01f58f8b939afe9340ce2673ca39',
  'sources/en/novelonline/build.gradle.kts':
      '55eef4dc124636b54956e09d1c896b107ace3b78',
  'sources/en/novelonline/main/src/ireader/novelonline/NovelOnline.kt':
      '6f2bbc1c20880b47b8a4f78dbfc14e90df3768d4',
  'sources/en/wuxiaworld/build.gradle.kts':
      'c2f7e1f3f846279db76caa682f04531bfd9d40d1',
  'sources/en/wuxiaworld/main/src/ireader/wuxiaworld/Item.kt':
      '3f11bdc145ca75332dadd0bf1ef479cfb8074bd4',
  'sources/en/wuxiaworld/main/src/ireader/wuxiaworld/PopularDTO.kt':
      '6941c57e6cc07cc67f5f7bedb3e79ae0d1d67541',
  'sources/en/wuxiaworld/main/src/ireader/wuxiaworld/Wuxiaworld.kt':
      'ac8b4f6eb4cd582a80eb460f3a1348eae9fffe25',
  'sources/en/novelfire/build.gradle.kts':
      '486abb8fb3ceb6bc136ced5b335f01da2e47d77b',
  'sources/en/novelfire/main/src/ireader/novelfire/Novelfire.kt':
      '6bba731f4a2dabaebfc7bf4bb99eeb9b0a3a7e28',
  'sources/ar/arabnovels/build.gradle.kts':
      '60bd5d2b1378be669f21a3294a1910f889b58e58',
  'sources/ar/arabnovels/main/src/ireader/arabnovels/ArabNovels.kt':
      'e52a972ca7106ced5a264889ab21d2291a4ebdd3',
  'sources/ar/seanovel/build.gradle.kts':
      '524623e24934d2a6b0985364fa7bc9b3a19da1e7',
  'sources/ar/seanovel/main/src/ireader/seanovel/SeaNovel.kt':
      'd8a3d859c3a14c40d7c992d631fb9e71394cdc59',
  'sources/en/kaystls/build.gradle.kts':
      '6a34ed449afe36c98c6bb50e19bedc3c43ac5905',
  'sources/en/kaystls/main/src/ireader/kaystls/KaysTranslations.kt':
      '9cff876dbeac06342d8f64aa5fcd1825388d6355',
  'sources/en/wuxiaworldsiteco/build.gradle.kts':
      '8ca0baf47f2cdda615ea5dec022a58a9f0c4376a',
  'sources/en/wuxiaworldsiteco/main/src/ireader/wuxiaworldsiteco/WuxiaWorld.kt':
      'e0816ab5abe33a4d68c8109c2ec24212d1a69813',
  'sources/en/wuxiaworldsite/build.gradle.kts':
      '84f3aeb4dfe3ba9da7a4e57a355e63ff5e03883c',
  'sources/en/wuxiaworldsite/main/src/ireader/wuxiaworldsite/WuxiaWorld.kt':
      '5a9c7205a8bbbecf3d06b80b54244ccc3afa7b2b',
  'sources/ar/novelarab/build.gradle.kts':
      'e3ec87a3500c40df6d7fffa2cc0cbe1ea86b190a',
  'sources/ar/novelarab/main/src/ireader/novelarab/NovelArab.kt':
      '8111b9b1b59cdfbd62de8d9980bbda18c6b2eea6',
  'extensions/chapter/main/ireader/chapter/ChapterReader.kt':
      '8c9b4ddfb5f30450d119d775f5fccb7ffb5ffb87',
  'sources/en/ranobes/build.gradle.kts':
      '6dea21728009c33aa8ff48c2b8e071a3cf809ef9',
  'sources/en/ranobes/main/src/ireader/ranobes/Chapter.kt':
      '90ff963923a5f7537bcaca87e82bbc49c2b8b9d8',
  'sources/en/ranobes/main/src/ireader/ranobes/ChapterDTO.kt':
      '52a6dbc47329d3cd7bf6127b82fa5310b3a1eeb4',
  'sources/en/ranobes/main/src/ireader/ranobes/Ranobes.kt':
      'c853e9ef74d29d3f22eb02ea6acb11f4f75d1e5d',
  'sources/ru/ranobes/build.gradle.kts':
      '4abcab42d0823cfae310e39da68ff9f1a0fc045a',
  'sources/ru/ranobes/main/src/ireader/ranobes/Ranobes.kt':
      'a066b8eb0694b2353dceea07c6126580686c2301',
  'sources/en/lightnovels/build.gradle.kts':
      '51932756ee3f711fbc2e4bbd43b565c2eabc605d',
  'sources/en/lightnovels/main/src/ireader/lightnovels/LightNovel.kt':
      'f260efd4c93505a28c2dc7eacfdacb366bf3ee0b',
  'sources/en/lightnovels/main/src/ireader/lightnovels/books_dto/BookListDTO.kt':
      '6d9104728dd4982897260f94f8e8d184ffb4d853',
  'sources/en/lightnovels/main/src/ireader/lightnovels/books_dto/Result.kt':
      '6777148ec6b6a545cac2e3fcd4ad47f626e7fc09',
  'sources/en/lightnovels/main/src/ireader/lightnovels/chapter_dto/ChapterDTO.kt':
      'd5cdf0976ab07484fddbe047c9359f9b7f6b737e',
  'sources/en/lightnovels/main/src/ireader/lightnovels/chapter_dto/Result.kt':
      'a942bffd435d37df40db99a00a521493cc469e6a',
  'sources/en/lightnovels/main/src/ireader/lightnovels/content_dto/CachedChapterInfo.kt':
      '108dbe6f5b1e61c1424def4ac120e3d2eae29add',
  'sources/en/lightnovels/main/src/ireader/lightnovels/content_dto/ContentDTO.kt':
      '53c2875f272a4e44f6b6e6addfc1521ed2e04618',
  'sources/en/lightnovels/main/src/ireader/lightnovels/content_dto/PageProps.kt':
      '45f616445d2f9d6de8f1a932bb16e5777ce47bf4',
  'sources/en/lightnovels/main/src/ireader/lightnovels/detail_dto/Author.kt':
      '2008b22bddeaa6e479ddcf97d1aac0152e23d0ca',
  'sources/en/lightnovels/main/src/ireader/lightnovels/detail_dto/NovelDetail.kt':
      '8a0d528fdf9c5a638cf6695fe8ed238d0762e8aa',
  'sources/en/lightnovels/main/src/ireader/lightnovels/detail_dto/NovelInfo.kt':
      '396ba3c7cf08830edbba47bf836b2b2e206d7c04',
  'sources/en/lightnovels/main/src/ireader/lightnovels/detail_dto/PageProps.kt':
      '1418771d4d259237fe9d66b869d676dd93557db7',
  'sources/en/lightnovels/main/src/ireader/lightnovels/search_dto/Result.kt':
      '76f7d3c6d7e0461ccaf5f64232fd9dbb4d84649f',
  'sources/en/lightnovels/main/src/ireader/lightnovels/search_dto/ResultX.kt':
      '428e93704a6f477b1dbc3985547f58ee33cea0b1',
  'sources/en/lightnovels/main/src/ireader/lightnovels/search_dto/SearchDTO.kt':
      '6e089ad036c4e7108b47f8db571f420cdeb42d14',
  'sources/en/lightnovels/main/src/ireader/lightnovels/search_dto/SearchResult.kt':
      '0fc2f3976882c642ff9e212e31d1fdb7db079cfe',
  'sources/en/novelsonline/build.gradle.kts':
      '55d2ee6738f8d835eb17045e87d214cfe6d16316',
  'sources/en/novelsonline/main/src/ireader/novelsonline/NovelsOnline.kt':
      '06c9d0942935335126b56ffc76fdb86a82262eeb',
  'sources/en/webnovel/build.gradle.kts':
      '6e886152fe6e87802bb88f02717cb81f05e3d112',
  'sources/en/webnovel/main/src/ireader/webnovel/Webnovel.kt':
      'adda501303970ce1840cac9cecc01a4cdb33c0f3',
  'sources/en/webnovelcom/build.gradle.kts':
      'b0fa205941486bb8c3b6235502fbbcef306d38b1',
  'sources/en/webnovelcom/main/src/ireader/webnovelcom/Webnovel.kt':
      'dcf4d59a4b2e28e57605e4e2306ca98b2594b1dd',
  'sources/tu/fenrirscans/build.gradle.kts':
      '4a794e11ba6717b29a8a9378b9bbc07d9c3cd747',
  'sources/tu/fenrirscans/main/src/ireader/fenrirscans/FenrirScans.kt':
      'f114bc106b5cefc3818ed41d0ee118aa6a3ce9fa',
  'sources/tu/novelokur/build.gradle.kts':
      'cb8a57331e1d02c8ff33ecbeb20cc9b57ddce6aa',
  'sources/tu/novelokur/main/src/ireader/novelokur/NovelOkur.kt':
      '9f7fc06a6d069de755ce0019e13ba2c69b564cd3',
  'sources/en/fenrir/build.gradle.kts':
      'f6bf7d3400f46257dd2c4b719483a3c95e709348',
  'sources/en/fenrir/main/src/ireader/fenrir/Fenrir.kt':
      '355300bbcc61aaadffa9f347acc4b1e1e38bbccb',
  'sources/en/fenrirrealm/build.gradle.kts':
      '975ee5dbd0b32b48ba591a84776a7baeb05b5bcb',
  'sources/en/fenrirrealm/main/src/ireader/fenrirrealm/FenrirRealm.kt':
      '03c7e7ff17b6bd8556f67e1fde5de7c47aee696c',
  'sources/ar/sunovels/build.gradle.kts':
      'e3833a9e35489feec2e5ac2ffdaeed6147bf12cf',
  'sources/ar/sunovels/main/src/ireader/sunovels/Sunovels.kt':
      '574a92149c5a397baed7d22e6b7d0adf75f1b375',
  'sources/zh/novel543/build.gradle.kts':
      '45c8eda12ead26573004ad98b51d07668a4c17a5',
  'sources/zh/novel543/main/src/ireader/novel543/Novel543.kt':
      '4ad6f1703beb3bd9fed60f8a565d2615bd6da4ac',
  'sources/zh/quanben/build.gradle.kts':
      '7ed5c20f14451e6c0df6f81c667483f10969879c',
  'sources/zh/quanben/main/src/ireader/quanben/Quanben.kt':
      '871e4a8d0f1512770c6e7e8b686dc340daa2d5fd',
  'sources/zh/shu69/build.gradle.kts':
      '7803821930346a2b23265302eb2cf1102a7f833a',
  'sources/zh/shu69/main/src/ireader/shu69/Shu69.kt':
      'bfbbd324019e796984960a4eeb1b0ebbafa30b65',
  'sources/en/novelbin/build.gradle.kts':
      '30e32c311966d6d6678b468022581fdf9318d55d',
  'sources/en/novelbin/main/src/ireader/novelbin/NovelBin.kt':
      '10d2f7846f1a4e9797def30a638e457b009b2c79',
  'sources/en/readnovelfull/build.gradle.kts':
      '9f35e14d4a95178ac5558249726988bf5a200e2e',
  'sources/en/readnovelfull/main/src/ireader/readnovelfull/ReadNovelFull.kt':
      '6030760e014f2ffea2c5a51639b2c57e02824e2c',
  'sources/multisrc/madara/tunovelaligera/src/ireader/tunovelaligera/TuNovelaLigera.kt':
      '70b5c7b5eb676878f0ac99b66fc981440261f1f8',
  'sources/pt/tsundoku/build.gradle.kts':
      'a369c9136143806f9c9b1c074d79795f3d4b33de',
  'sources/pt/tsundoku/main/src/ireader/tsundoku/Tsundoku.kt':
      '61c75701333a62e1ef0b9b994eaf9dfd9481394d',
  'sources/jp/kakuyomu/build.gradle.kts':
      '7394b2ae389ff970b38f4dc478f6ef93ce2b9c49',
  'sources/jp/kakuyomu/main/src/ireader/kakuyomu/Kakuyomu.kt':
      'ac677a97c09d2436af31c02f8e938aa639f838f3',
  'sources/ar/realmnovel/build.gradle.kts':
      'ae7bfb4460f1b7d41b14257757fcebc8567bebc4',
  'sources/ar/realmnovel/main/src/ireader/realmnovel/Realmnovel.kt':
      'c36073dcc074ce745de3406296e1735a201f5492',
  'sources/tu/novebo/build.gradle.kts':
      'faece3ec914d453e295b5ddc8cc49d0b7f6d77e7',
  'sources/tu/novebo/main/src/ireader/novebo/Novebo.kt':
      '37e4e9148814f817d599437f841cc3e0cece8781',
  'sources/tu/novelgecesi/build.gradle.kts':
      'a7d6b401413e222b1b3315144c62d0246c6faae4',
  'sources/tu/novelgecesi/main/src/ireader/novelgecesi/NovelGecesi.kt':
      'cfabcc4a0b27987b0b5d6806d079a6121602b99b',
  'sources/en/brightnovels/build.gradle.kts':
      'b5730636b858d99fb90cd2185057ad30e4d7ca47',
  'sources/en/brightnovels/main/src/ireader/brightnovels/BrightNovels.kt':
      '88a782281acaf87fef2d99292e3e6d2a65dad47c',
  'sources/en/wattpad/build.gradle.kts':
      'e72ebe5260096d68e4a2070c12a182879c58222c',
  'sources/en/wattpad/main/src/ireader/wattpad/Wattpad.kt':
      'efcf5a604d42308cb1db6f12b1b0db92ba90ea16',
  'sources/en/wuxiaclick/build.gradle.kts':
      '94a4c0876485f69ff3f979121309f3e697e799c3',
  'sources/en/wuxiaclick/main/src/ireader/wuxiaclick/WuxiaClick.kt':
      '5366e7363c2937865dc0ad817f80f09d1fca9c87',
  'sources/multisrc/madara/arnovel/src/ireader/arnovel/ArNovel.kt':
      '63770738bf78a74cb56dd09920bd1ad44b096463',
  'sources/multisrc/madara/main/src/ireader/madara/MadaraNovelArchive.kt':
      '2d6c6d742554199c24d28518d2d8c7d566b1166a',
  'sources/multisrc/madara/translatinotaku/src/ireader/translatinotaku/TranslatinOtaku.kt':
      'eccd9a48c75f0df653e3ff3904e633e9ca501c3c',
  'sources/en/allnovelfull/build.gradle.kts':
      'cbbf859d0e89a369b3fbb1379f6b75e36d0a68c0',
  'sources/en/allnovelfull/main/src/ireader/allnovelfull/AllNovelFull.kt':
      '1142514bee561c60e72ece85e77781c7cdd271d8',
  'sources/en/novelfull/build.gradle.kts':
      '60d020a9171add153cc24b7f882349fab6dcf391',
  'sources/en/novelfull/main/src/ireader/novelfull/NovelFull.kt':
      '23398480a86fb5a34c7d36db5f6094cb51b3c32e',
  'sources/ar/rewayahfans/build.gradle.kts':
      '443edf94bc639d1e1081c09383ec089c2cbc3bbc',
  'sources/ar/rewayahfans/main/src/ireader/rewayahfans/Rewayahfans.kt':
      '8c6651b447e34962b3998c98fcdd8fc9e64052b8',
  'sources/ar/rewayatfans/build.gradle.kts':
      'fcf3951e4fcad8cecc1a33dfcf616f94f543df85',
  'sources/ar/rewayatfans/main/src/ireader/rewayatfans/Rewayatfans.kt':
      '1f27f4f1b7e8f8f8a9ede168b46540583ac042c7',
  'sources/en/leafstudio/build.gradle.kts':
      '9cf20df036d3777242b881b64dc50a6a16527a96',
  'sources/en/leafstudio/main/src/ireader/leafstudio/LeafStudio.kt':
      '15dfe8a554df1aef517e0151dfce7612fb4fb2f3',
  'sources/en/novelhall/build.gradle.kts':
      'a1c05073c058a6c8527806a078719bb49083b70c',
  'sources/en/novelhall/main/src/ireader/novelhall/NovelHall.kt':
      '0fb5f9274a1a28d00c8432f0226a5b5cb849eed4',
  'sources/ru/jaomix/build.gradle.kts':
      '02094cef473a4dc5fbad86c71d19a2dfce22a3ac',
  'sources/ru/jaomix/main/src/ireader/jaomix/Jaomix.kt':
      '687e6fc82ebb67f64278b021f85a413b200e39f3',
  'sources/en/coolnovel/build.gradle.kts':
      'd8732142cfe9adc6a70763a53231d994a07bc6b7',
  'sources/en/coolnovel/main/src/ireader/daonovel/CoolNovel.kt':
      '8bf2962279b0ab5cfb863369f177b67348f21ddf',
  'sources/en/noveltop1net/build.gradle.kts':
      'f8a1fb625eb1e5eb656cdd76eabc22129ebe08c7',
  'sources/en/noveltop1net/main/src/ireader/noveltop1net/NovelTop1Net.kt':
      'aaaf9da30598cf4734883614cb90afc6fe7e6de4',
  'sources/en/pawread/build.gradle.kts':
      '1ffbe0a5f55de1b92d92b4da2fdc9a7347f34af9',
  'sources/en/pawread/main/src/ireader/pawread/Pawread.kt':
      '3cddd4638ee1763a45de0340a0ff9fd645c7919d',
  'sources/en/royalroad/build.gradle.kts':
      '4f5fee62c620896028b34a72bf2a393810632be7',
  'sources/en/royalroad/main/src/ireader/royalroad/RoyalRoad.kt':
      '0bbd2ad578aef224d88700a4acc19180b1fa51d3',
  'sources/en/scribblehub/build.gradle.kts':
      '9e26b0e7ce6ba18e2f98f09f2019aaff06023495',
  'sources/en/scribblehub/main/src/ireader/scribblehub/Scribblehub.kt':
      'd7f131699649ea17d6bc1f4272e83b6cacfc3797',
  'sources/en/webnovelsite/build.gradle.kts':
      '0ed233bcbe58d020b32f8f2027f7e184df2520a2',
  'sources/en/webnovelsite/main/src/ireader/webnovelsite/WebNovelSite.kt':
      '7e03c11d0c226ee7aded9cd25efdb09129e8b78a',
  'sources/fr/chireads/build.gradle.kts':
      '5267303a6147b40fda568645c9907bae44f9af45',
  'sources/fr/chireads/main/src/ireader/chireads/Chireads.kt':
      'd859c89302c2d8a7cc9a73f595f9ef2668a07239',
  'sources/in/indowebnovel/build.gradle.kts':
      'aad3df980d44636bebc6f065e5eaa127561eda57',
  'sources/in/indowebnovel/main/src/ireader/indowebnovel/IndoWebNovel.kt':
      'b723d1ffdf6131d300aac4117a700dbdc60556c0',
  'sources/multisrc/skynovel/build.gradle.kts':
      '903cf099f2995f5f58bdf7c7dfae764a43459110',
  'sources/multisrc/skynovel/main/src/ireader/skynovelmodel/SkyNovelModel.kt':
      'b3f8164f298dcc5ef2b1ad7df89d1a4517f6d53a',
  'sources/multisrc/skynovel/main/src/ireader/wbnovel/WbNovel.kt':
      'c8fb03d30bb55dd2b0a47c12641fd226285fd603',
  'sources/multisrc/readnovelfull/allnovel/src/ireader/allnovel/AllNovel.kt':
      '49754a859f61451590ad0b3d529abafe4c6bc9da',
  'sources/multisrc/readnovelfull/build.gradle.kts':
      '47ecf9db3d931a7a099fca6cb9819881d4cdadea',
  'sources/multisrc/readnovelfull/main/src/ireader/readnovelfull/ReadNovelFullScraper.kt':
      '5e840ef837089f94818d9eb63eafeaa17f5e0109',
  'sources/multisrc/mtlnovel/build.gradle.kts':
      'b50f5701c80b1bf039990800a21dcd3bc811226b',
  'sources/multisrc/mtlnovel/main/src/ireader/mtlnovelmodel/Item.kt':
      '425cea16cdfe497aece013a4d8d2236f2dd8d675',
  'sources/multisrc/mtlnovel/main/src/ireader/mtlnovelmodel/MtlNovel.kt':
      'a868b4d4d227f31e648020cb94fb45805a3c06d4',
  'sources/multisrc/mtlnovel/main/src/ireader/mtlnovelmodel/Result.kt':
      '7807bd3f96576dd84646b2e1520154566a205742',
  'sources/multisrc/mtlnovel/main/src/ireader/mtlnovelmodel/mtlSearchItem.kt':
      '04368c1df71487d96bd511e013c1b14a88fd3780',
  'sources/multisrc/mtlnovel/mtlnovelen/src/ireader/mtlnovelen/MtlNovelEn.kt':
      '2460f1b3748821392d6700c295385da9ed482a34',
  'sources/multisrc/mtlnovel/mtlnoveles/src/ireader/mtlnoveles/MtlNovelEs.kt':
      '77c8407c47b159fb71314dfb5f498cf41df0d3a3',
  'sources/multisrc/mtlnovel/mtlnovelfr/src/ireader/mtlnovelfr/MtlNovelFr.kt':
      'ac959884e539c272db82fcb2fb7dbeaf95231bba',
  'sources/multisrc/mtlnovel/mtlnovelin/src/ireader/mtlnovelin/MtlNovelIn.kt':
      '5a4b6bca965d66d3c77075f750fc379322138df0',
  'sources/en/freewebnovel/build.gradle.kts':
      '2d87920009d2f964cc22a0f8d6658866da4f2564',
  'sources/en/freewebnovel/main/src/ireader/freewebnovel/FreeWebNovel.kt':
      '0be96714787be6f30aaa6744bd9e507925a84b4a',
  'sources/en/freewebnovel/main/src/ireader/freewebnovel/KsoupHelpers.kt':
      '139f3ff756e0a20d2223a3817aed8bcef0fb658f',
  'docs/source-api/src/commonMain/kotlin/ireader/core/source/SourceFactory.kt':
      '9ee430946deb43fe4bd6a91b5bd5771d2b62611e',
  'sources/multisrc/readwn/build.gradle.kts':
      '5b8a0a95c2968237223e0ac24ba5c165ed4dcb52',
  'sources/multisrc/readwn/fanmtl/src/ireader/fanmtl/FanMTL.kt':
      '4da1bdf239f1f14755cd16389e7f787c049ea87f',
  'sources/multisrc/readwn/ltnovel/src/ireader/ltnovel/Ltnovel.kt':
      '9ded2012496757d21b0da9948874a2f44844d1a9',
  'sources/multisrc/readwn/main/src/ireader/readwn/ReaderWnScraper.kt':
      'ae615f244fb409b36019d17cacad7180886c67df',
  'sources/multisrc/readwn/novelmt/src/ireader/novelmt/Readwn.kt':
      '2ee6c8a23a6cac02e4a20bc51128d48e1c57ce24',
  'sources/multisrc/readwn/readwn/src/ireader/readwn/Readwn.kt':
      'e557a13067548fd776f3bab3ca7e3c50cf8ed639',
  'sources/multisrc/readwn/wuxiabox/src/ireader/wuxiabox/Wuxiabox.kt':
      '466b5c1931f0e87559c82db4f56f44abc235d1e5',
  'sources/multisrc/readwn/wuxiafox/src/ireader/wuxiafox/Wuxiafox.kt':
      '19bd77f4a9e424307b48e53be8e9d4dcdef6fff0',
  'sources/multisrc/readwn/wuxiaspot/src/ireader/wuxiaspot/WuxiaSpot.kt':
      '407b21111aff94ae725fe7e86f7e31b7738e1311',
  'sources/multisrc/readwn/wuxiav/src/ireader/wuxiav/WuxiaV.kt':
      'fa7c64d9bf7882c04c88fa577a2d42c8ebad2139',
  'annotations/src/commonMain/kotlin/tachiyomix/annotations/MadaraSource.kt':
      '9eddc6bf6087cca3484512d612ccda2df05627f6',
  'compiler/src/main/kotlin/ThemeSourceProcessor.kt':
      '650fcbaa7ea661e05fa4ef011587f5bd3d23c71c',
  'sources/multisrc/madara/armtl/src/ireader/armtl/ArMtl.kt':
      '60180aafce565c7a1173f7d22b470401b8593c40',
  'sources/multisrc/madara/bonnovel/src/ireader/bonnovel/BonNovel.kt':
      '527b871fec6f73020045020c89f41daadc017f34',
  'sources/multisrc/madara/boxnovel/src/ireader/boxnovel/BoxNovel.kt':
      'dc42370e080721d4328f3af1e7a973d5b91dfe1e',
  'sources/multisrc/madara/build.gradle.kts':
      'b53086aa34c88ce0f1f13798948bd6480b0bb9ae',
  'sources/multisrc/madara/clicknovel/src/ireader/clicknovel/ClickNovel.kt':
      'c5e6d644d3ed27bd3affa88ae79843e11cb35dcf',
  'sources/multisrc/madara/cratenovel/src/ireader/cratenovel/CrateNovel.kt':
      'f8322b30df307c48c5b8e572b73fa2f704866cf5',
  'sources/multisrc/madara/fantasyworldonline/src/ireader/fantasyworldonline/FantasyWorldOnline.kt':
      'e96809b11197e101448c046bece71a4eb12af5a0',
  'sources/multisrc/madara/fenrirtranslations/src/ireader/fenrirtranslations/FenrirTranslations.kt':
      '7271c383c966654acf7d1c54a7fce8714bc8f915',
  'sources/multisrc/madara/firstkissnovel/src/ireader/firstkissnovel/FirstKissNovel.kt':
      'b846dbf71e79becb2bd3c19d2eafd6ed8cbb4ac8',
  'sources/multisrc/madara/foxaholic/src/ireader/foxaholic/Foxaholic.kt':
      'b926f7ace29cc73102d85b9e68fd6c83cc0a73e7',
  'sources/multisrc/madara/freefullnovel/src/ireader/freefullnovel/FreeFullNovel.kt':
      'd97cf9b2ad36dee3a8564533a35e172ad3d6cc8b',
  'sources/multisrc/madara/freenovel/src/ireader/freenovel/Freenovel.kt':
      'bf10a2d827ea084da4a51af89f513a3a0d8fe89d',
  'sources/multisrc/madara/lightnovelheaven/src/ireader/lightnovelheaven/LightNovelHeaven.kt':
      '7d58435c3b7af4947cb952f07bff1c7ca27ded84',
  'sources/multisrc/madara/lnmtlfr/src/ireader/lnmtlfr/Lnmtlfr.kt':
      '3e862304b7584b8e0b6a1a9a4b400321cc1221a4',
  'sources/multisrc/madara/lunarletters/src/ireader/lunarletters/LunarLetters.kt':
      '7ce2e9b2e2a18d384a537c089f9cbacd47c0fb6b',
  'sources/multisrc/madara/main/src/ireader/madara/Madara.kt':
      '0727bc78e1a521502c8b9d6af9d8995acd44fffb',
  'sources/multisrc/madara/main/src/ireader/madara/Path.kt':
      '92921276d430ee7871b0bb864ad3f1099be754d3',
  'sources/multisrc/madara/massnovel/src/ireader/massnovel/MassNovel.kt':
      '0a07914999c7abd11d2425f6825eccf047fac950',
  'sources/multisrc/madara/meionovel/src/ireader/meionovel/MeioNovel.kt':
      '4bbd08b5b93cde75a5aa01e21acd6c402cf404e1',
  'sources/multisrc/madara/mixednovelnet/src/ireader/mixednovelnet/MixedNovelNet.kt':
      'afa94bda3980c81bb6e5395bfd55a6505beadb49',
  'sources/multisrc/madara/morenovel/src/ireader/morenovel/MoreNovel.kt':
      '8f1e86959cadb3577d3441eaa70dfdee7b624fbc',
  'sources/multisrc/madara/mtlnovelclub/src/ireader/mtlnovelclub/MTLNovelClub.kt':
      'ba1685f5ad9903cb694fe86dc186a01d7bfe4a27',
  'sources/multisrc/madara/myboxnovel/src/ireader/myboxnovel/MyBoxNovel.kt':
      '10b401a73c5dff95840ccc543bd3a038cb795412',
  'sources/multisrc/madara/mysticalseries/src/ireader/mysticalseries/MysticalSeries.kt':
      '150cf6ed24a0d192c2bb5f6504f357214e2a2630',
  'sources/multisrc/madara/neosekaitranslations/src/ireader/neosekaitranslations/Neosekaitranslations.kt':
      'e04978ff20c78b1e31071fa6fbb69bb23a032726',
  'sources/multisrc/madara/newnovelorg/src/ireader/newnovelorg/NewNovelOrg.kt':
      '044f2388f4128a65638c4f0069f7cbfa09607674',
  'sources/multisrc/madara/novel4up/src/ireader/novel4up/Novel4Up.kt':
      '4944cc2a411b22bf81a57d0e2cb725c3375fcb81',
  'sources/multisrc/madara/novelmultiverse/src/ireader/novelmultiverse/NovelMultiverse.kt':
      '4ea40045eb94d6b4c9f570fb1ed3ec697b00a44b',
  'sources/multisrc/madara/noveltranslate/src/ireader/noveltranslate/NovelTranslate.kt':
      '420646d0f34f7dcdef1de037f8457229099470dd',
  'sources/multisrc/madara/onekissnovel/src/ireader/onekissnovel/OneKissNovel.kt':
      'bef42b95acaf5aa047c805ac2b162d514017f10a',
  'sources/multisrc/madara/randomnovel/src/ireader/randomnovel/RandomNovel.kt':
      '46cf9ec968624eef76e28e5f1c033e414fe7a569',
  'sources/multisrc/madara/readwebnovels/src/ireader/readwebnovels/ReadWebNovels.kt':
      '82baa616e8ec8861653a26922fed8052a2660766',
  'sources/multisrc/madara/sleepytranslations/src/ireader/sleepytranslations/SleepyTranslations.kt':
      '2dc0da7f5beca92d39b6a9774d80edb96ca8af14',
  'sources/multisrc/madara/sonicmtl/src/ireader/sonicmtl/SonicMTL.kt':
      '33f41627ae193dd9d6300eedd4d35dec7e168481',
  'sources/multisrc/madara/turkcelightnovels/src/ireader/turkcelightnovels/TurkceLightNovels.kt':
      'f8c18513ab1cea136d0e0ace9c462b6696725f75',
  'sources/multisrc/madara/usefulnovel/src/ireader/usefulnovel/UsefulNovel.kt':
      'ad382b662143aaaad0aeb4446b8d83c2ae63c3b7',
  'sources/multisrc/madara/webnovelover/src/ireader/webnovelover/WebNovelLover.kt':
      '221158ac731d99042fc09fcce9fb3b9c0d481348',
  'sources/multisrc/madara/zetrotranslation/src/ireader/zetrotranslation/ZetroTranslation.kt':
      '4a15cd9a74543adea7ebbb721b949bb4656a2343',
  'sources/multisrc/madara/zinnovel/src/ireader/zinnovel/Zinnovel.kt':
      '33551e12549a5f58b9502a632d6b9326ed26a052',
  'sources/en/mydramanovel/main/src/ireader/mydramanovel/MyDamaNovel.kt':
      '1f7022d3e28f17111816a10fc0a18ebd518cb3e7',
  'sources/en/mydramanovel/build.gradle.kts':
      'd7a172e6f4482730e28a3288ca4c1539544fdc74',
  'sources/fr/noveldeglace/main/src/ireader/noveldeglace/NovelDeGlace.kt':
      '4471bdfa879b375ff42d42d9c45ace4b727f6734',
  'sources/fr/noveldeglace/build.gradle.kts':
      'dc28914d90da6c5a125a2ca25fa44d838718bcd0',
};
const _indexRevision = '13c305b18d6061dd185095f1d468b28d2ab76f1e';
const _samples = {
  'ireader.noveltime.ar': 0,
  'ireader.galaxynovels.ar': 0,
  'ireader.mtlarabic.ar': 0,
  'ireader.kolnovel.ar': 0,
  'ireader.novelonline.en': 0,
  'ireader.wuxiaworld.en': 0,
  'ireader.novelfire.en': 0,
  'ireader.arabnovels.ar': 0,
  'ireader.seanovel.ar': 0,
  'ireader.kaystranslations.en': 0,
  'ireader.wuxiaworldsiteco.en': 0,
  'ireader.wuxiaworldsite.en': 0,
  'ireader.novelarab.ar': 0,
  'ireader.ranobes.en': 0,
  'ireader.ranobes.ru': 0,
  'ireader.lightnovelsme.en': 0,
  'ireader.novelsonline.en': 0,
  'ireader.webnovel.en': 0,
  'ireader.webnovelcom.en': 0,
  'ireader.fenrirscans.tu': 0,
  'ireader.novelokur.tu': 0,
  'ireader.fenrir.en': 0,
  'ireader.fenrirrealm.en': 0,
  'ireader.sunovels.ar': 0,
  'ireader.novel543.zh': 0,
  'ireader.quanben.zh': 0,
  'ireader.shu69.zh': 0,
  'ireader.novelbin.en': 0,
  'ireader.readnovelfull.en': 0,
  'ireader.tsundoku.pt': 0,
  'ireader.tunovelaligera.es': 0,
  'ireader.kakuyomu.jp': 0,
  'ireader.novebo.tu': 0,
  'ireader.novelgecesi.tu': 0,
  'ireader.realmnovel.ar': 0,
  'ireader.brightnovels.en': 0,
  'ireader.wattpad.en': 0,
  'ireader.wuxiaclick.en': 0,
  'ireader.arnovel.ar': 0,
  'ireader.translatinotaku.en': 0,
  'ireader.allnovelfull.en': 0,
  'ireader.novelfull.en': 0,
  'ireader.jaomix.ru': 0,
  'ireader.leafstudio.en': 0,
  'ireader.novelhall.en': 0,
  'ireader.rewayahfans.ar': 0,
  'ireader.rewayatfans.ar': 0,
  'ireader.indowebnovel.in': 0,
  'ireader.chireads.fr': 0,
  'ireader.coolnovel.en': 0,
  'ireader.pawread.en': 0,
  'ireader.noveltop1net.en': 0,
  'ireader.scribblehub.en': 0,
  'ireader.royalroad.en': 0,
  'ireader.webnovelsite.en': 0,
  'ireader.wbnovel.in': 0,
  'ireader.allnovel.en': 0,
  'ireader.mtlnovelen.en': 0,
  'ireader.mtlnoveles.es': 0,
  'ireader.mtlnovelfr.fr': 0,
  'ireader.mtlnovelin.in': 0,
  'ireader.freewebnovel.en': 0,
  'ireader.fanmtl.en': 0,
  'ireader.ltnovel.en': 0,
  'ireader.novelmt.en': 0,
  'ireader.readwn.en': 0,
  'ireader.wuxiabox.en': 0,
  'ireader.wuxiafox.en': 0,
  'ireader.wuxiaspot.en': 0,
  'ireader.wuxiav.en': 0,
  'ireader.mydramanovel.en': 3,
  'ireader.noveldeglace.fr': 1,
  'ireader.armtl.ar': 0,
  'ireader.bonnovel.en': 0,
  'ireader.boxnovel.en': 0,
  'ireader.clicknovel.en': 0,
  'ireader.cratenovel.en': 0,
  'ireader.fantasyworldonline.en': 0,
  'ireader.fenrirtranslations.en': 0,
  'ireader.firstkissnovel.en': 0,
  'ireader.foxaholic.multi': 0,
  'ireader.freefullnovel.en': 0,
  'ireader.freenovel.en': 0,
  'ireader.lightnovelheaven.en': 0,
  'ireader.lnmtlfr.fr': 0,
  'ireader.lunarletters.en': 0,
  'ireader.massnovel.fr': 0,
  'ireader.meionovel.in': 0,
  'ireader.mixednovelnet.en': 0,
  'ireader.morenovel.in': 0,
  'ireader.mtlnovelclub.en': 0,
  'ireader.myboxnovel.en': 0,
  'ireader.mysticalseries.en': 0,
  'ireader.neosekaitranslations.en': 0,
  'ireader.newnovelorg.en': 0,
  'ireader.novel4up.ar': 0,
  'ireader.novelmultiverse.en': 0,
  'ireader.noveltranslate.en': 0,
  'ireader.onekissnovel.en': 0,
  'ireader.randomnovel.en': 0,
  'ireader.readwebnovels.en': 0,
  'ireader.sleepytranslations.en': 0,
  'ireader.sonicmtl.en': 0,
  'ireader.turkcelightnovels.tu': 0,
  'ireader.usefulnovel.en': 0,
  'ireader.webnovelover.en': 0,
  'ireader.zetrotranslation.en': 0,
  'ireader.zinnovel.en': 0,
};

Future<String> _git(List<String> args) async {
  final parent = File.fromUri(Platform.script).parent.parent.parent.parent;
  final result = await Process.run('git', [
    '-C',
    '${parent.path}/IReader-extensions',
    ...args,
  ], stdoutEncoding: utf8);
  if (result.exitCode != 0)
    throw StateError(
      'Missing sibling IReader-extensions checkout or repository snapshot.',
    );
  return (result.stdout as String).trim();
}

// The 104-entry baseline was fixed at the 61-edition milestone. Each row
// must remain pinned to the native snapshot, even when it becomes installable.
void _checkInventory(SourceBatch review) {
  final docs = File.fromUri(
    Platform.script.resolve('../../docs/source-ports.md'),
  ).readAsLinesSync();
  const totals = {
    'Opt-in': 12,
    'Media': 21,
    'Origin': 2,
    'Protected': 1,
    'Books': 3,
    'Text': 11,
    'Individual': 54,
  };
  final counts = <String, int>{};
  final ready = review.sources.map((s) => s.edition!.packageName).toSet();
  final preview = review.extensions.map((e) => e.packageName).toSet();
  final all = {
    for (final e in [
      ...review.extensions,
      ...review.sources.map((s) => s.edition!),
    ])
      e.packageName: e,
  };
  final seen = <String>{};
  for (final line in docs.skipWhile(
    (line) => line != '<!-- native-inventory -->',
  )) {
    if (line == '<!-- end-native-inventory -->') break;
    if (!line.startsWith('| `ireader.')) continue;
    final fields = line
        .split('|')
        .map((s) => s.replaceAll('`', '').trim())
        .toList();
    if (fields.length != 7) throw StateError('Malformed inventory row.');
    final pkg = fields[1], group = fields[4];
    final item = all[pkg];
    if (item == null ||
        item.version != fields[2] ||
        item.id != fields[3] ||
        item.adult != (group == 'Opt-in') ||
        !totals.containsKey(group) ||
        fields[5] != (ready.contains(pkg) ? 'Reviewed' : 'Preview') ||
        !seen.add(pkg)) {
      throw StateError('Recheck inventory identity or status for $pkg.');
    }
    counts.update(group, (n) => n + 1, ifAbsent: () => 1);
  }
  if (seen.length != 104 ||
      !seen.containsAll(preview) ||
      totals.entries.any((e) => counts[e.key] != e.value)) {
    throw StateError(
      'Recheck the 104 native inventory entries and their statuses.',
    );
  }
}

Future<void> main(List<String> arguments) async {
  if (arguments.isNotEmpty &&
      (arguments.length != 1 || arguments.single != '--live')) {
    throw ArgumentError('Use --live for optional site checks.');
  }
  final tree = await _git(['ls-tree', '-r', 'HEAD', '--', ..._blobs.keys]);
  final actual = <String, String>{};
  for (final row in const LineSplitter().convert(tree)) {
    final fields = row.split('\t');
    if (fields.length == 2) actual[fields[1]] = fields.first.split(' ').last;
  }
  for (final item in _blobs.entries) {
    if (actual[item.key] != item.value) {
      throw StateError(
        'Review upstream changes to ${item.key} before trusting this port.',
      );
    }
  }
  final json = await _git(['show', '$_indexRevision:index.min.json']);
  final review = decodeSources(json);
  if (review.rejected != 0 ||
      review.sources.length != _samples.length ||
      review.extensions.length + review.sources.length != 165) {
    throw StateError(
      'Index coverage changed. Review supported and unavailable editions.',
    );
  }
  _checkInventory(review);
  if (review.sources.where((source) => source.edition!.adult).length != 6) {
    throw StateError('Recheck the reviewed opt-in editions.');
  }
  final ordered = review.sources.where((source) => source.orders.length > 1);
  if (ordered.length != 76 ||
      ordered.any(
        (source) => source.orders.toSet().length != source.orders.length,
      )) {
    throw StateError('Recheck supported listing orders and their defaults.');
  }
  final transport = SourceHttp();
  final catalog = HtmlCatalog(
    load: transport.get,
    postChapters: transport.postChapters,
    postSearch: transport.postSearch,
    postListing: transport.postListing,
  );
  for (final source in review.sources) {
    final item = source.edition!;
    final sample = _samples[item.packageName];
    if (sample == null)
      throw StateError('Unexpected package ${item.packageName}');
    stdout.writeln(
      '${item.packageName} ${item.version} ${item.id} ${source.base.host}',
    );
    // The optional network smoke test never requests flagged sites.
    if (arguments.isEmpty || item.adult) continue;
    try {
      final books = await catalog.browse(source, '', 1);
      if (books.length <= sample)
        throw const SourceFailure('Too few series for the sample.');
      final detail = await catalog.details(source, books[sample]);
      if (detail.chapters.length <= sample)
        throw const SourceFailure('Too few chapters for the sample.');
      final text = await catalog.read(source, detail.chapters[sample]);
      stdout.writeln(
        '${books.length} titles, ${detail.chapters.length} chapters, ${text.length} characters.',
      );
    } on SourceFailure catch (error) {
      stderr.writeln('${source.name} failed. ${error.message}');
      exitCode = 1;
    }
  }
}
