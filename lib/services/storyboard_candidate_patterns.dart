// Adapted from Legado NG 18f1160b, BasicStoryboardSource,
// StoryboardUnquotedVoiceEvidence and StoryboardSpeakerEvidence.
// Coordinates stay in the input string. Unicode properties use Dart syntax.
part of 'storyboard_candidates.dart';

final _retellsStoryOutLoud = RegExp(
  r'(?:[说說问問答]道|[讲講述叙敘]道|[说說讲講]|曰|(?<!知)道)[：:]\s*$',
  unicode: true,
);
final _oralStoryOpening = RegExp(
  r'(?:我|吾|予|余)(?:(?:昨(?:天|夜|晚)|方才|那(?:天|夜|晚)|刚才|剛才|昔[时時]|曾(?:经經)?))?(?:[梦夢](?:[见見到]|逢|遇)|[记記]得那(?:天|夜|晚)|[亲親]眼[见見]|[亲親][耳]听[见見])',
  unicode: true,
);
final _spokenTurnWithinAccount = RegExp(
  r'(?:[说說问問答][道曰]|道|曰|[说說问問]|[对對]答|[回答应應][了道]?|叫道|喊道)[：:]\s*$',
  unicode: true,
);
final _resumesOralAccount = RegExp(
  r'(?:^|[。；，！？,;!?」”])\s*([\p{Script=Han}]{2,10}?)(?:[说說讲講]|[说說讲講问問]道|曰)[：:]\s*[「“][^「」“”]{0,90}[」”]\s*[。；;]?\s*[\p{Script=Han}]{1,10}?(?:[说說答问問](?:道)?|曰)[：:]\s*[「“](?:願備聽|愿备听|[願愿][聽听]|[請请][講讲说說]|[願愿][聞闻]其[詳详]|洗耳恭[聽听]|[說说][來来][聽听][聽听])[。！!？?，,\s]*[」”]\s*[。；;]?\s*\1[：:]\s*$',
  unicode: true,
);
final _storytellerReflectsAfterQuote = RegExp(
  r'\s*(?:[回追][思想憶忆]|念及[此昔]|[忆憶]及[此昔]|至今(?:仍|尚|每|[还還])|[我吾予余臣妾孤](?:[当當][时時]|至今|想[来來])|此情此景)',
  unicode: true,
);
final _nestedSpokenReport = RegExp(
  r'(?:[说說]|[问問答][道曰]|道|曰)[：:]\s*$',
  unicode: true,
);
final _citesWrittenWords = RegExp(
  r'(?:引(?:用|文|文曰)|所[谓謂]|[书書诗詩经經]|其[词詞]|典籍|古[人语語]|信(?:上|中)|[写寫](?:着|著)|[题題铭銘]|名(?:之)?|[称稱](?:之)?)(?:[曰说說云雲]|[作为為])?[：:]\s*$',
  unicode: true,
);
final _leadCue = RegExp(
  r'(?:(?:回答道|接着说|追问|反问|问道|笑道|说道|答道|回道|应声道|应道|喊道|叫道|解释道|开口道|开口问|开口说|说了句|回答|发问|补充道|传音道|(?:打听|刺探|探问)(?:消息|情况|情报|口风)?|说|问|答|喊|道)|(?:心想|心说|心道|暗道|想道|心[里中](?:想|暗道|默念|补充|嘀咕)))[：:]$',
  unicode: true,
);
final _tailCue = RegExp(
  r'^[^。！？；：]{0,24}(?:(?:回答道|接着说|追问|反问|问道|笑道|说道|答道|回道|应声道|应道|喊道|叫道|解释道|开口道|开口问|开口说|说了句|回答|发问|补充道|传音道|(?:打听|刺探|探问)(?:消息|情况|情报|口风)?|说|问|答|喊|道)|(?:心想|心说|心道|暗道|想道|心[里中](?:想|暗道|默念|补充|嘀咕)))[，,。！？!?；;]?$',
  unicode: true,
);
final _collectiveSilentPrayerCue = RegExp(
  r'(?:^|[。！？!?，,])(?:人[们們]|大家|[众眾]人)(?:在)?心[中里裏](?:都|各自)?(?:默[默地]?)?(?:祈[祷禱]|默[祷禱])(?:[着著])?[：:]?$',
  unicode: true,
);
final _firstPersonThoughtIntro = RegExp(
  r'(?:^|[，,；;。！？!?\s]|于是|於是|这时|這時)我(?:自己解[释釋][说說]|想|心想|心道|心[里裏裡中](?:暗自)?想)$',
  unicode: true,
);
final _reflectiveAction = RegExp(
  r'(?:^|[。！？!?；;，,])\s*我[^。！？!?，,:：]{0,24}(?:[踌躊][躇蹰躕]|[迟遲]疑|[独獨]坐|坐在|沉思|出神|[闭閉]眼)[^。！？!?，,:：]{0,35}[，,](?:暗自|不禁|忽然|[转轉]念|[细細][细細])?想[，,]\s*$',
  unicode: true,
);
final _recalledFirstPersonDoubt = RegExp(
  r'(?:^|[。！？!?])\s*我(?:又|便|不禁)?(?:想起|想到|念及|忽想)[^。！？!?,，]{1,32}[,，](?:心中|心[里裡裏])?(?:十分|甚是|大是|顿[时時]|頓時|不由得|又|好生)?(?:疑心|疑惑|[纳納]闷|納悶|[怀懷]疑|[踌躊]躇)[,，]\s*',
  unicode: true,
);
final _finishesThinking = RegExp(
  r'(?<=[。！？!?])\s*(?:想[罢罷]了?|想完了?)[,，。]',
  unicode: true,
);
final _reflectiveCue = RegExp(
  r'[，,](?:暗自|不禁|忽然|[转轉]念|[细細][细細])?想[，,]\s*',
  unicode: true,
);
final _reflectiveResumption = RegExp(
  r'(?:[。！？!?]|[，,][—……]*)\s*(?=(?:但|而)?(?:随[后後]|接[着著]|便|才|又)?(?:我)?(?:回[过過]神|回到眼前|抬起[头頭]|[静靜][听聽]|[睁睜][开開]眼|站起(?:身|来|來)?|起身|[转轉]身|自笑))',
  unicode: true,
);
final _explicitInnerVoice = RegExp(
  r'(?:暗想|默想|忖道|[寻尋]思|心[里裏裡中][^。！？!?；;：:]{0,16}?[觉覺]得)[：:]',
  unicode: true,
);
final _silentDirectQuestion = RegExp(
  r'(?:^|[。！？!?，,])\s*(?:默念|默想|暗自想)\s*(?:[：:]\s*)?([^。！？!?；;“”「」]{3,95}[？?])(?=\s*(?:幸|恰|忽|于是|於是|抬[头頭]|回[头頭]|便))',
  unicode: true,
);
final _interrogativeInSilentQuestion = RegExp(
  r'(?:怎|那得|哪[得里裏裡儿兒]|何以|何必|岂|豈|是否|[为為]什[么麼]|是不是)',
  unicode: true,
);
final _nextPhysicalAction = RegExp(
  r'(?<=[。！？!?：:…])(?:隨即|随即|當下|当下|想[罷罢]|回[过過]神|[转轉]身|站起身|起身)',
  unicode: true,
);
final _sustainedMentalLead = RegExp(
  r'(?:想道|想[着著]了|[转轉]而一想|做(?:些|点|點)?(?:[别別]的|其他)?(?:思[维維]|思考)|(?:[发發]生|生出|泛起)[^。！？!?，,:：]{0,14}(?:[怜憐][悯憫]|[伤傷]感|悔恨|[愧歉][疚意])的心情)[，,：:]',
  unicode: true,
);
final _returnsFromMentalSpeech = RegExp(
  r'(?<=[。！？!?…])(?:(?:[他她])(?:想道|想到[这這][里裏裡儿兒]了?|想到了[这這][里裏裡儿兒]|于是|於是|[转轉]身|回[过過]神|[抬擡]起[头頭])|(?:于是|於是)[\p{Script=Han}]{2,9}(?:先生|女士|[总總]算|便|就|也|才)|[\p{Script=Han}]{2,9}(?:忽而(?:假[设設]|又[觉覺]得)|[将將]手[表錶]一看))',
  unicode: true,
);
final _briefThoughtBeforeSpeaking = RegExp(
  r'(?:心[中里裏裡](?:想道|暗想)|暗忖|默想)[，,]\s*([^。！？!?；;“”「」]{2,70}[。！？!?])(?=\s*(?:又|遂|便|接[着著])[说說问問答]道[：:]\s*[“「])',
  unicode: true,
);
final _seesTimeBeforeThinking = RegExp(
  r'[他她\p{Script=Han}]{1,8}(?:[将將]手[表錶]一看|看了看(?:手[表錶]|[钟鐘][表錶]))[，,](?=(?:啊[，,])?(?:[时時][间間]|[时時]候))',
  unicode: true,
);
final _startsIndirectThought = RegExp(
  r'^(?:以[为為]|想到|[觉覺]得|想起|估[计計]|知道|[发發][现現])',
  unicode: true,
);
final _hasUpcomingThought = RegExp(
  r'^(?:啊[，,])?[^。！？!?]{0,10}(?:想[着著]了|想到[这里這裏裡])[:：]',
  unicode: true,
);
final _indirectThoughtLead = RegExp(
  r'(?:^|[。！？!?])([\p{Script=Han}]{2,9}?)(?:想[来來]想去|反[复覆]思量)[，,](?:以[为為]|[觉覺]得)',
  unicode: true,
);
final _turnsIntoOwnComplaint = RegExp(
  r'(?<=[。！？!?…])[^。！？!?…\s]{1,22}?(?:真是|实在|實在)(?:可恨|荒唐|可笑|气人|氣人|不该|不該)[！!](?=(?:倘若|假若|假如|若非|要是|要不是|如果))',
  unicode: true,
);
final _explicitPrivateReflection = RegExp(
  r'(?:心[里裏裡中](?:(?:默默|暗暗|暗自|独自|獨自|静静|靜靜)(?:地)?)?想|心想|暗想|默想)[：:]\s*',
  unicode: true,
);
final _thoughtTransition = RegExp(
  r'(?<=[。！？!?])\s*(?:又(?:一)?想|[转轉]而(?:一)?想|[转轉]念(?:一)?想|再(?:一)?想|反[过過]来想)[，,：:]\s*',
  unicode: true,
);
final _recalledJudgmentInThought = RegExp(
  r'(?<=[。！？!?])\s*(?:不[过過]|可是|但(?:是)?|只是)\s*[他她](?:方才|刚才|剛才)?[说說]得(?:似乎|倒|也|的[确確]|确[实實]){0,3}(?:有(?:道)?理|[对對])[：:]\s*',
  unicode: true,
);
final _endsPrivateReflection = RegExp(
  r'(?<=[。！？!?])\s*(?:[他她](?:忽然|突然|这才|這才)?)(?:[抬擡][头頭]|[睁睜]眼|[站起]身|回[过過]神|[转轉]身|[开開]口|[继繼][续續]往|走到|快步走)',
  unicode: true,
);
final _silentJudgmentLead = RegExp(r'(?:暗想|默想|暗道|忖道)([：:]?)\s*', unicode: true);
final _directJudgment = RegExp(
  r'^(?:不料|想不到|[没沒]想到|真[没沒]想到|此人(?:大[约約概]|原[来來]|倒是|竟|准|定)|[这這那](?:位|人)[^。！？!?，,]{0,8}(?:倒是|竟|原[来來]|大[约約概]))',
  unicode: true,
);
final _returnsToSpokenReport = RegExp(
  r'[，,](?:便|遂|就|[随隨]即)(?:[开開]口|[说說问問答](?:道|曰)?|道|曰)[：:]\s*(?=[“「『"])',
  unicode: true,
);
final _presentMomentObligation = RegExp(
  r'^(?:目今|如今|眼下|此刻|[现現]在|目前)[^。！？!?：:“”「」]{0,35}(?:必[须須]|不可|不能不|不妨|[应應][该該]|得想(?:法|[办辦]法))',
  unicode: true,
);
final _thoughtSentenceStop = RegExp(r'[。！？!?…]', unicode: true);
final _privateReflectiveLead = RegExp(
  r'(?:私念|暗忖|心下暗想)\s*[：:]?\s*(?=我(?![的方军軍]))',
  unicode: true,
);
final _returnsToPhysicalAction = RegExp(
  r'[，,](?:遂|於是|于是|隨即|随即|當下|当下)(?:止|[停站坐走跑退挪抬拾放取伸]|回[头頭]|[转轉]身)(?=[\p{Script=Han}])',
  unicode: true,
);
final _finalQuestions = RegExp(
  r'(?<=[。！？!?])([^。！？!?；;“”「」『』"]{2,88}[？?])([^。！？!?；;“”「」『』"]{2,88}[？?])\s*$',
  unicode: true,
);
final _explicitQuestionWord = RegExp(
  r'(?:[谁誰]|什[么麼]|是不是|[会會]不[会會]|能不能|怎|[几幾]|[为為]何|[该該]不[该該]|[愿願]不[愿願]|要不要|是否)',
  unicode: true,
);
final _privateReflection = RegExp(
  r'(?:想(?:[着著起])?(?:[他她]的|自己的)?心事|(?:獨独自|一[个人個人])[^\p{P}]{0,16}沉思|[温溫][习習][着著][^。！？!?]{1,55}[话話][，,](?:[实實]在)?又?[忧憂愁喜])',
  unicode: true,
);
final _performedVerseIntro = RegExp(
  r'(?:(?:宣|[诵誦])偈[云雲曰]|(?:吟[诵誦]?|[诵誦]|唱)[道曰云雲]|歌[道曰])[：:，,]$',
  unicode: true,
);
final _countedCoupletIntro = RegExp(
  r'(?:高[声聲]?|低[声聲]?|[轻輕]声|[纵縱]声|[开開]口|朗[声聲])(?:吟[诵誦]?|[诵誦念]|[读讀])[^。！？!?:：“”「」]{0,20}《[^《》]{1,30}》[二两兩]句(?:[，,](?:道|曰|云|雲))?[：:]\s*$',
  unicode: true,
);
final _quotedTurnBeforeVerse = RegExp(
  r'[」”』]([\p{Script=Han}·]{2,10}?)(?:[答問问笑][曰道]|曰|[说說问問答喊叫](?:道)?)[：:]\s*$',
  unicode: true,
);
final _reportedVerseReply = RegExp(
  r'^[\p{Script=Han}·]{2,10}?(?:[答問问笑][曰道]|曰|[说說问問答喊叫](?:道)?)[：:]\s*[「“『"]',
  unicode: true,
);
final _lamentIntro = RegExp(
  r'(?:痛哭|哭[诉訴]|大哭|[泣啜](?:了)?[诉訴])(?:了)?(?:一[场場声聲回]|道|曰)?[：:]\s*$',
  unicode: true,
);
final _lamentEnded = RegExp(
  r'^(?:哭(?:[罢罷毕畢]|了(?:[几幾数數多]日|一[会會阵陣場场]))|收住(?:了)?哭[声聲])',
  unicode: true,
);
final _stanzaLine = RegExp(
  r'(?:[\p{Script=Han}]{3,12}[，,、]){1,3}[\p{Script=Han}]{3,12}[。！？.!?]',
  unicode: true,
);
final _citedVerseSource = RegExp(
  r'(?:古[诗詩语語人]|先[贤賢]|俗[语語谚諺]|民[谚諺]|谚语|諺語|[诗詩]句|[经經][书書]|佛[经經]|史[书書]|[旧舊][书書])',
  unicode: true,
);
final _verseFirstLine = RegExp(r'(\p{Script=Han}{4,12})[，,、]', unicode: true);
final _verseLastLine = RegExp(r'(\p{Script=Han}{4,12})[。！？.!?]', unicode: true);
final _performedVerseLine = RegExp(
  r'(\p{Script=Han}{3,15})[，,、](\p{Script=Han}{3,15})[。！？.!?；;]',
  unicode: true,
);
final _affectiveThought = RegExp(
  r'(?:心中|心里|心裏|心底)(?:仍|不禁|不由|不免|暗暗|一[阵陣]){0,2}(?:后怕|後怕|[庆慶]幸|懊悔|悔恨|一[惊驚]|暗喜)[，,]\s*(?=幸好|[还還]好|好在|糟了|不好|早知道|怎[么麼][会會])',
  unicode: true,
);
final _firstPersonInnerSpeech = RegExp(
  r'(?:想\s*(?=(?:怎[么麼]|[为為][什甚][么麼]|[难難]道|莫非|[岂豈]非)(?:我|俺|朕|吾|余))|(?:暗想|暗自想|心想)\s*(?=(?:若|倘(?:若|使)?|如果|要是)[^。！？!?“”「」『』]{2,45}[，,][^。！？!?“”「」『』]{0,6}(?:我(?![国國军軍方邦])|咱[们們]?|俺|吾|朕))|(?:自己想|心想|心[里裏裡中](?:暗自)?想)[，,]\s*(?=我(?:[这這][话話]|[这這](?:一句|一[问問答]|答[话話])|[还還]是|[该該]|[应應][该該]|怎[么麼]|本(?:来來|就)|何苦|真不)))',
  unicode: true,
);
final _inwardSpeechIntroducer = RegExp(
  r'(?:(?:想[着著]有了|一想|心想|[心胸][里裏裡中](?:曾|又|正|暗自)?(?:想[着著]?|[琢捉]磨|[盘盤]算)|[规規警]戒[着著]?自己)(?![起念到去过過出来來的])(?:[，,：:]|(?=[㐀-鿿]))|(?:心[里裏裡中][^。！？”“]{0,18}?(?:疑惑|[纳納][闷悶]|疑[阵陣]|[嘀滴]咕)|(?:十分|非常|大[为為])[为為][难難])(?:了)?[。？！!?，,：:])\s*',
  unicode: true,
);
final _hasInwardFrame = RegExp(
  r'(?:心[里裏裡中]|想着|想著|便[觉覺]得|(?<![谁誰])(?<![谁誰][能曾会會])想到|[揣猜]测|[揣猜]測|思[索绪緒]|默想|为难|為難|默不作[声聲]|[暗盤盘]算)',
  unicode: true,
);
final _narrativeResumption = RegExp(
  r'(?<=[。！!？?；;])[ 　]*(?:(?:意念|主意|念[头頭]|[计計]策|心意)(?:想定|已定|拿定|[决決]定)|(?:因此|于是|於是|[这這]才)[,，]?(?:[他她])?(?:只|就|又|仍|便|才)?(?:借[着著]|拿|捧|打[开開]|把|[将將]|[转轉]身|抬[头頭]|回到|走|[说說])|(?:[这這][样樣]|如此|[这這][么麼])一想|(?:可是|但是|然而)在[这這那][^。！？]{2,12}之[际際]|(?:父[亲親]|母[亲親]|[爷爺][爷爺]|奶奶|[师師][父傅]|[长長]辈)在床[上边邊][^。！？]{0,9}(?:睡熟|睡[着著]|醒|[躺卧臥]下)|心(?:里|裏|裡|中)?既(?:定|安)|(?:[他她])?(?:一[边邊]|正)?(?:(?:[这這]|那)[么麼]|如此)想[着著]|想到(?:[这這][里裏裡]|此[处處])|(?:再也|仍然)(?:不敢|不愿|不願)(?:看|等|[写寫]|[读讀]|[说說]|[问問])了[,，](?:便|就|才)(?:熄|停|跑|走|收起|[关關]|[转轉]身)|[这這]么想[来來])',
  unicode: true,
);
final _innerAlternativeAtSentenceStart = RegExp(
  r'(?<=[。！？!?])(?:[如若倘]其[^。！？!?，,]{1,10}[，,]|(?:[这這][个個]?(?:[当當][儿兒]|[时時][候刻])|此[时時]|此刻)[，,](?:要[说說]|如[说說]|若是|倘若|要是))',
  unicode: true,
);
final _innerAlternativeFrame = RegExp(
  r'(?:[悬懸](?:揣|想)|[揣臆][度想]|心[里裏裡中](?:的意思|[^。！？!?]{0,15}(?:[为為][难難]|踌躇|躊躇|[盘盤]算|[琢捉]磨)))',
  unicode: true,
);
final _summarizedInThirdPerson = RegExp(
  r'(?<=[。！？!?])([㐀-鿿]{2,6}?)(?:一念(?:[旋转轉]|又|既|忽|迭|才|[渐漸])|念[头頭](?:一[转轉]|甫定|起而)|[转轉]念之后)',
  unicode: true,
);
final _interiorFirstPerson = RegExp(
  r'(?:我(?![国國军軍方邦])|咱(?:[们們])?|俺|朕|吾)',
  unicode: true,
);
final _interiorQuestion = RegExp(
  r'(?:[为為][什甚][么麼]|怎么|怎麼|怎[样樣]|[难難]道|哪里|哪裡|何以|何妨|[岂豈]不|莫非|[凭憑]什么)',
  unicode: true,
);
final _interiorConnective = RegExp(
  r'^(?:然而|可是|但(?:是)?|[还還]有|到底|不料|[没沒]想到)',
  unicode: true,
);
final _inwardSelfNaming = RegExp(
  r'(?<=[，,])(?:不料|未料|[没沒]想到|想不到)我([㐀-鿿·]{2,5}?)(?:竟(?:然)?|也(?:能|有|[会會])|居然)[^。！？!?“”]{2,34}[。！？!?]',
  unicode: true,
);
final _indirectReport = RegExp(
  r'^(?:(?:原来|原來)?是(?:[他她]|[对對]方)|[他她](?:自己)?(?:[说說][过過]|曾[说說])|[听聽][说說])',
  unicode: true,
);
final _thoughtSpeakerChange = RegExp(
  r'(?:应[声聲]道|應[聲声]道|[开開]口[说說问問]|[说說问問答]道|笑道|喝道)[：:]$',
  unicode: true,
);
final _proseSentenceBreak = RegExp(r'[。！？!?]+[……]*', unicode: true);
final _aloudToSelf = RegExp(r'(?:自言自[语語]|自己安慰自己|自我安慰)[：:]\s*', unicode: true);
final _aloudMention = RegExp(
  r'[，,](?:[说說][时時]|[说說]到[这這][里裏裡儿兒]|[说說]完[这這][话話])[^。！？!?]{0,35}(?:[听聽][见見到]|[开開]口[说說])',
  unicode: true,
);
final _unmarkedReflectiveEnding = RegExp(
  r'(?:便|又|就|才|[随隨]即)(?:更|又)?想道[：:，,]?([㐀-鿿]{2,25}(?:[吗嗎呢吧呀啦罢罷])[！!？?](?:[也还還又][^。！？!?“”「」『』]{2,34}[。！？!?])?)\s*$',
  unicode: true,
);
final _deliberateThought = RegExp(
  r'(?:[，,。！!？?]|^)\s*(?:心想|暗忖|暗自想)\s*((?:[还還倒]不如|不如|不妨|索性|干脆|乾脆)[^。！？!?“”「」『』；;]{4,65}?(?:也好|吧))(?=[。！？!?]|[，,](?:[随隨]后|[随隨]後|便|就|于是|於是|[转轉]身|接[着著])|$)',
  unicode: true,
);
final _explicitlyPosedThought = RegExp(
  r'(?:心[下中](?:一|暗自)?想[，,]|心想[，,]|(?:正|又|仍)?在[细細]想|在[他她]想)\s*(?=(?:不如|[这這]些|[这這]等|何必|怎[么麼]|甚[么麼]|什[么麼]|[难難]道|[许許]多[^。！？!?，,]{1,16}不都))',
  unicode: true,
);
final _resumesAfterDirectThought = RegExp(
  r'^(?:[他她](?:用|必[须須]|随即|隨即|只得)|随即|隨即|遂即|于是|於是|便[与與向])',
  unicode: true,
);
final _seriesOfPersonalQuestions = RegExp(
  r'^(?:什[么麼]|甚[么麼]|怎[么麼]|何必|[难難]道)',
  unicode: true,
);
final _repeatedThoughtOrder = RegExp(
  r'((?:快|[赶趕]快|[赶趕][紧緊]|[别別]|不要)[\p{Script=Han}]{2,8})[，,]\1[。！？!?]',
  unicode: true,
);
final _precedingMentalImage = RegExp(
  r'(?:[脑腦]中[回迴]旋|[脑腦]海(?:中|里|裡)?浮[现現]|幻想)',
  unicode: true,
);
final _resumesFromMentalImage = RegExp(
  r'^(?:[…。！？!? ]*)?(?:[他她]?(?:幻想|遐想)[结結]束|[他她]?(?:幻想|遐想)(?:終了|告[终終])|[^。！？!?]{2,9}心中(?:正|又)?翻[着著])',
  unicode: true,
);
final _standaloneLaugh = RegExp(
  r'哈(?:[，,、\s。！？!?.…]*哈){1,20}[。！？!?.…]+',
  unicode: true,
);
final _announcedSpeaking = RegExp(
  r'(?:[说說问問答喊叫]道|[说說问問答喊叫])[：:]$',
  unicode: true,
);
final _peopleLaughingTogether = RegExp(
  r'(?:[众眾]人|大[伙夥]儿?|大家|[他她][们們]|[几幾][个個]人)(?:又|也|全|都|便|一[起齐齊]|[跟随隨][着著])*[^。！？]{0,7}笑',
  unicode: true,
);
final _repeatedAnimalImitation = RegExp(
  r'^(([喵汪咩哞嗷哒噠吱咯])[…\.]{1,7}\2[…\.]{0,7})',
  unicode: true,
);
final _actuallyCalledByPeople = RegExp(
  r'^[，,]?(?:[\p{Script=Han}]{1,4}[叫鸣鳴][？?])?(?:不是|并非|並非)[\p{Script=Han}]{1,5}[叫鸣鳴][，,][^。！？!?，,]{1,17}的人(?:们|們)?(?:在)?叫',
  unicode: true,
);
final _supplementalThought = RegExp(
  r'(?:心想|心说|心道|暗道|想道|心[里中](?:想|暗道|默念|补充|嘀咕))(?:了(?:一|半)句)?[：:]\s*',
  unicode: true,
);
final _spokenBracket = RegExp(
  r'（[^（）]{1,200}）|\([^()]{1,200}\)',
  unicode: true,
);
final _mediumCue = RegExp(
  r'(?:广播|无线电|耳麦|听筒|对讲机|扬声器|喇叭|耳机|通讯器|电话|脑海|声音|语音|电台)',
  unicode: true,
);
final _vocalCue = RegExp(
  r'(?:响起|传来|响了|报告|回话|口头|开口|答复|回应|听见|听到)',
  unicode: true,
);
final _dashTurn = RegExp(r'^[—–－]{2,}\s*(?=[^—–－……。！？\s])', unicode: true);
final _directReflectionLead = RegExp(
  r'(?:^|[。！!？?])(?:一路上|回去的路上|[走行]在路上|[过過]了片刻|[这這]一刻)?(?:[我他她])?(?:暗自|忍不住|又|便)?想[：:，,]\s*',
  unicode: true,
);
final _repeatedLaughterSpoken = RegExp(
  r'(哈(?:[，,、\s…]*哈){1,8}[，,…]*)(?=(?:[我他她])?(?:不禁|忽然|顿时|頓時)?一[阵陣声聲][^。?!！？]{0,14}笑[声聲])',
  unicode: true,
);
final _shortReactionMadeAloud = RegExp(
  r'(?<=[，,])((?:哇|唉[哟唷呦]|哎[哟唷呦]|呀|啊))(?=(?:的)?一[声聲][，,](?:滑|跌|摔|[惊驚]|跳|哭|扭))',
  unicode: true,
);
final _sentenceEnd = RegExp(r'[。！？!?；;]+', unicode: true);
final _groupPhoneticRecital = RegExp(
  r'(?:全[体體](?:一[起同齐齊])?|一[起同齐齊]|[齐齊][声聲])(?:[练練](?:[习習])?拼音[,，、])?(?:唱|念|[读讀]|拼[读讀])[：:]?\s*([\p{Script=Latin}]{1,4}(?:[、,，]\s*[\p{Script=Latin}]{1,4}){2,15})(?=[。.!！?？;；]|$)',
  unicode: true,
);
final _fullWidthThought = RegExp(r'（[^（）]{3,200}）', unicode: true);
final _parentheticalThoughtAttribution = RegExp(
  r'^(?:想(?:到|及|起)这|想到這)|(?:心里|心裡|心中|内心)[^。！？]{0,20}(?:想道|思道|感慨(?:道)?|感[叹嘆](?:道)?|嘀咕(?:道)?|疑惑|暗道)(?:了)?[。！？]?$',
  unicode: true,
);
final _introducesUnquotedWords = RegExp(
  r'(?:^|[。！？!?，,；;])\s*[我他她](?:又|接[着著]|笑[着著]|低[声聲]|高[声聲])?[说說答](?:道)?[，,：:]?(?=我)',
  unicode: true,
);
final _inflectedDirectQuestion = RegExp(
  r'[问問](?:道|了句)?[，,：:]?([\p{Script=Han}]{2,12}(?:了不|了[嗎吗麼么]|得[了着著][不嗎吗])(?:[，,！？!?。]))',
  unicode: true,
);
final _unquotedSpeechAside = RegExp(
  r'[，,](?:(?:[一兩两](?:位|名|个|個)|那[位个個])[\p{Script=Han}]{1,6}|(?:[我他她]|[\p{Script=Han}]{2,5}?))(?:(?:[仰抬低][头頭]|[笑哭][着著]|[低高輕轻][声聲]|[点點][头頭]|回[头頭]|又|接[着著]){0,3})[说說问問答](?:道)?(?=[，,：:。！？!?]|$)',
  unicode: true,
);
final _independentJudgment = RegExp(
  r'[\p{Script=Han}]{1,12}(?:总[要得该]|總[要得該]|当然|當然|何必)[\p{Script=Han}]{1,14}',
  unicode: true,
);
final _newReportInsideClause = RegExp(
  r'(?:听[见見说說]|聽[見说說]|[转轉]告|[说說](?:到|起|明)|以[为為]|[认認][为為])',
  unicode: true,
);
final _publiclyAnnouncesOrder = RegExp(
  r'^((?:天子|[国國]王|[国國]主|皇[帝上]|太后|[圣聖]上|君王|女王|[摄攝]政王))[^：:。！？!?]{0,25}(?:[颁頒告宣][布讀读]?|[传傳][下宣讀读]?)(?:[圣聖御]旨|命令|[军軍]令)(?:[说說]道|道|曰)[：:]$',
  unicode: true,
);
final _decreeHeardByAudience = RegExp(
  r'^(?:[圣聖御]旨|旨意|命令|[军軍]令)(?:一[宣布下出]|[传傳][毕畢完下]|已[毕畢宣]|[宣布][毕畢完]|宣布[后後])[，,。！？!?]',
  unicode: true,
);
final _rulerFirstPerson = RegExp(
  r'(?:^|[。，！？!?,])\s*(?:朕|寡人|孤(?:家|王)?|本王)(?=[\p{Script=Han}])',
  unicode: true,
);
final _translatorAside = RegExp(
  r'[（(](?:意[为為]|意思是|[译譯][为為作文]|中文是|也就是[说說])',
  unicode: true,
);
final _formula1 = RegExp(
  r'(?:狂呼|[惊驚]呼|高喊)((?:白日|[当當]真|活)?[见見]鬼|[着著]火(?:了)?|有鬼|抓[贼賊]|救命|冤枉)(?=[，,。！？!?])',
  unicode: true,
);
final _formula2 = RegExp(
  r'(?:叫|喊|嚷)(?:了)?一[声聲][：:]?(阿[呀哟喲]|哎[呀哟喲]|老[爷爺]|太太|[爷爺][爷爺]|奶奶|大[哥姐]|[救饶饒]命|住手)(?=[，,。！？!?])',
  unicode: true,
);
final _formula3 = RegExp(
  r'(?:便|就|遂|才|又)道(不妨|莫急|且慢|慢[着著]|放心|[别別]急|不必)[，,](?=(?:遂|[随隨]即|立刻|便|一[边邊]))',
  unicode: true,
);
final _formula4 = RegExp(
  r'[口嘴][裏裡里内內中](?:便|忙|[随隨]即)?(?:嚷|喊|叫)[着著][：:]?([\p{Script=Han}]{2,6}(?:[请請]|快)[^。！？!?，,“”「」]{1,16})(?=[，,。！？!?])',
  unicode: true,
);
final _formula5 = RegExp(
  r'(?:笑|朗[声聲]|低[声聲]|柔[声聲])[说說道]([\p{Script=Han}]{2,8}(?:辛苦|受累|[劳勞]苦)了[。！？!?])',
  unicode: true,
);
final _formula6 = RegExp(
  r'(?:[又亦也便就][说說道]|[说說]道)([宁寧]可[^。！？!?，,]{2,15}[，,]不(?:可|愿|願|肯)[^。！？!?，,]{2,15})(?=[，,。！？!?])',
  unicode: true,
);
final _formula7 = RegExp(
  r'[说說道][，,]([^。！？!?“”「」『』"]{8,85}[。！？!?])(?=[说說][着著][，,])',
  unicode: true,
);
final _formula8 = RegExp(
  r'[说說][^。！？!?“”「」"]{6,80}[，,](你[们們]?(?:看|瞧|[听聽])[^。！？!?，,“”「」:：]{2,25}[吗嗎么麼呢])(?=[，,](?:[吓嚇]|[众眾]人[纷紛]|[在]?[场場]的[众眾]人))',
  unicode: true,
);
final _namedSilentLine = RegExp(
  r'([㐀-鿿·]{2,9}):[“「『"][.…]{2,8}[”」』"]',
  unicode: true,
);
final _standaloneInnerQuestion = RegExp(
  r'(?:我|吾|俺|咱)[^，,。！!”“]{2,27}[？?]',
  unicode: true,
);
final _transmittedReply = RegExp(
  r'(?:给了(?:回应|回答|答复)|回[应答]|答了一句)(?:道)?:$',
  unicode: true,
);
