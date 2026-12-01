# Copyright 2025-2026 Project N.E.K.O. Team
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""
Emotion-analysis prompt templates used by runtime expression / reaction systems.
"""

# Kelvin adaptation: exact upstream source slices; omit web/model/config imports and routes.
# ============================================================================
# i18n keyword tables for heuristic emotion classification.
# ============================================================================
# Dictionaries below are organized by language; system_router._infer_emotion_from_text uses
# helpers below to flatten them for substring matching. Add/change a language's words in
# its block without editing system_router.
# Data follows.

# Keywords per language and emotion (each match adds 1).
#
# zh and zh-TW are independent language blocks, not two spellings of the same table. Flatten
# into one cross-language table before substring matching (see *_flat helpers at file end), matching
# actual user text regardless of UI language. Traditional users typing '好開心' score only if Traditional spelling
# exists in table; `开心` matches none of those characters.
#
# Pair blocks entry by entry, including identical spellings such as `哈哈`, so changes on one side clearly show
# what to change on the other; dict.fromkeys removes duplicate entries during flattening, preventing duplicate scoring.
EMOTION_KEYWORDS_BY_LANG = {
    'zh': {
        'happy': ('哈哈', '嘿嘿', '嘻嘻', '开心', '高兴', '喜欢', '太棒', '可爱', '好耶', '真好', '好开心', '爱你'),
        'sad': ('难过', '伤心', '委屈', '想哭', '要哭', '哭了', '呜呜', '遗憾', '失落', '沮丧', '低落', '心疼', '欺负', '最怕'),
        'angry': ('气死', '生气', '烦死', '烦人', '真烦', '心烦', '恼火', '可恶', '炸毛', '火大',
                  # The `气得直跺脚` family was previously absent, so `他气得直跺脚` scored nothing on main.
                  # It previously seemed correct only because `学生气得` accidentally contains `生气` across the boundary.
                  '气炸', '气哭', '气得', '气坏', '气疯', '气愤'),
        'surprised': ('哇', '居然', '竟然', '不会吧', '啊这', '天哪', '真的假的', '怎么会'),
    },
    'zh-TW': {
        'happy': ('哈哈', '嘿嘿', '嘻嘻', '開心', '高興', '喜歡', '太棒', '可愛', '好耶', '真好', '好開心', '愛你'),
        'sad': ('難過', '傷心', '委屈', '想哭', '要哭', '哭了', '嗚嗚', '遺憾', '失落', '沮喪', '低落', '心疼', '欺負', '最怕'),
        'angry': ('氣死', '生氣', '煩死', '煩人', '真煩', '心煩', '惱火', '可惡', '炸毛', '火大',
                     '氣炸', '氣哭', '氣得', '氣壞', '氣瘋', '氣憤'),
        'surprised': ('哇', '居然', '竟然', '不會吧', '啊這', '天哪', '真的假的', '怎麼會'),
    },
    'en': {
        # English keywords use \b word boundaries in _count_keyword_hits, so bare
        # `happy/sad/surprised` do not match opposite-emotion embeddings such as `unhappy/unsurprised`.
        'happy': ('haha', 'hehe', 'happy', 'glad', 'lovely', 'yay', 'awesome'),
        'sad': ('sad', 'upset', 'depressed', 'regret', 'heartbroken'),
        'angry': ('angry', 'furious', 'annoyed', 'irritated', 'infuriating', 'outraged'),
        'surprised': ('wow', 'whoa', 'omg', 'unexpected', 'surprised'),
    },
    'ja': {
        'happy': ('うれしい', '嬉しい', '楽しい', 'かわいい', '好き', 'やった', '最高'),
        'sad': ('悲しい', 'つらい', '寂しい', '落ち込', 'しんどい', '泣きたい'),
        'angry': ('ムカつく', '腹立', 'うざい', 'イライラ', '腹が立'),
        'surprised': ('えっ', 'うそ', 'まじ', 'びっくり'),
    },
    'ko': {
        'happy': ('좋아', '행복', '기뻐', '신나', '귀여워', '좋다', '최고'),
        'sad': ('슬퍼', '우울', '속상', '서운', '힘들', '울고'),
        'angry': ('짜증', '화나', '열받', '빡쳐', '분노'),
        'surprised': ('헉', '우와', '설마', '깜짝'),
    },
    'ru': {
        'happy': ('счастлив', 'рада', 'весело', 'люблю', 'милый'),
        'sad': ('грустно', 'печально', 'обидно', 'жаль', 'тоск', 'плак'),
        'angry': ('злюсь', 'бесит', 'раздраж', 'ненавиж', 'разозли'),
        # `ого` (3 characters) falsely matches all `-ого` genitive endings (`мирового/другого/много`),
        # so remove it; remaining `ничего себе/внезапно/удив` cover genuine surprise.
        'surprised': ('ничего себе', 'внезапно', 'удив'),
    },
    'es': {
        'happy': ('feliz', 'alegre', 'contento', 'contenta', 'me encanta', 'genial', 'jaja'),
        'sad': ('triste', 'dolido', 'dolida', 'deprimido', 'deprimida', 'llorar', 'me duele'),
        'angry': ('enojado', 'enojada', 'furioso', 'furiosa', 'molesto', 'molesta', 'irritado', 'irritada'),
        'surprised': ('wow', 'vaya', 'no puede ser', 'en serio', 'sorprendido', 'sorprendida'),
    },
    'pt': {
        'happy': ('feliz', 'alegre', 'contente', 'adorei', 'amei', 'legal', 'haha'),
        'sad': ('triste', 'magoado', 'magoada', 'deprimido', 'deprimida', 'chorar', 'dói'),
        'angry': ('irritado', 'irritada', 'bravo', 'brava', 'zangado', 'zangada', 'furioso', 'furiosa'),
        'surprised': ('uau', 'nossa', 'não acredito', 'nao acredito', 'sério', 'serio', 'surpreso', 'surpresa'),
    },
}

# Strong aggressive/hostile expressions: heuristic angry score ×2 on match.
ANGRY_ATTACK_PATTERNS_BY_LANG = {
    'zh': ('气死', '真生气', '烦死了', '恼火', '可恶', '火大', '别烦我', '受不了', '闭嘴', '炸毛了', '气炸了'),
    'zh-TW': ('氣死', '真生氣', '煩死了', '惱火', '可惡', '火大', '別煩我', '受不了', '閉嘴', '炸毛了', '氣炸了'),
    'en': ('shut up', 'fuck off', 'go away', 'leave me alone', 'back off', 'knock it off'),
    'ja': ('うるさい', '黙れ', 'あっち行け', 'ふざけるな', 'ふざけんな'),
    'ko': ('닥쳐', '꺼져', '저리 가', '그만해'),
    'ru': ('заткнись', 'отвали', 'уйди', 'хватит уже'),
    'es': ('cállate', 'callate', 'vete', 'déjame en paz', 'dejame en paz', 'basta ya', 'aléjate'),
    'pt': ('cala a boca', 'vai embora', 'me deixa em paz', 'chega', 'para com isso'),
}

# Vulnerable/hurt expressions: heuristic sad score ×2 on match.
SAD_VULNERABLE_PATTERNS_BY_LANG = {
    'zh': ('委屈', '想哭', '要哭', '哭了', '呜呜', '别欺负', '不要欺负', '欺负我',
           '不要这样对我', '别这样对我', '最怕', '怕你这样说', '心里难受', '好难过', '可怜'),
    # `心裡` is not a mechanical conversion of `心里`: Taiwan uses `裡` for 'inside'; `心里` reads
    # differently. A Simplified/Traditional lookup table cannot infer such Taiwan orthography.
    'zh-TW': ('委屈', '想哭', '要哭', '哭了', '嗚嗚', '別欺負', '不要欺負', '欺負我',
              '不要這樣對我', '別這樣對我', '最怕', '怕你這樣說', '心裡難受', '好難過', '可憐'),
    'en': ('want to cry', 'feel hurt', 'feel awful', 'miss you so', 'broke my heart'),
    'ja': ('泣きたい', 'つらすぎ', '心が痛', '落ち込んで'),
    'ko': ('울고 싶', '너무 속상', '마음이 아프', '서러워'),
    'ru': ('хочется плакать', 'так больно', 'разбил сердце', 'очень обидно'),
    'es': ('quiero llorar', 'me duele', 'me siento herido', 'me siento herida', 'me rompió el corazón'),
    'pt': ('quero chorar', 'me machucou', 'me sinto magoado', 'me sinto magoada', 'partiu meu coração'),
}

# Affectionate/playful expressions: heuristic happy score +1 on match (only without sad/angry signals).
HAPPY_PLAYFUL_PATTERNS_BY_LANG = {
    'zh': ('哈哈', '嘿嘿', '嘻嘻', '贴贴', '撒娇', '可爱', '好耶'),
    'zh-TW': ('哈哈', '嘿嘿', '嘻嘻', '貼貼', '撒嬌', '可愛', '好耶'),
    'en': ('lol', 'yay', 'hehe', 'haha'),
    'ja': ('わーい', 'やったー', 'えへへ', 'うふふ'),
    'ko': ('히히', '헤헤', '꺄아', '신난다'),
    'ru': ('ура', 'хихи', 'хаха'),
    'es': ('jaja', 'jeje', 'yay', 'qué bien', 'que bien'),
    'pt': ('haha', 'hehe', 'eba', 'que bom'),
}

# Warning: this table uses **broad lookback** (within 14 characters before match), so include only words negating
# the target regardless of following text. Exclude modal compound negatives (`不会 / 不再 / 不算 / 未必`): they
# may negate **another** predicate in the clause; `我不会唱歌也很开心` would wrongly be classified emotionless.
# Those words belong to label parser's EMOTION_NEGATION_PREFIXES_BY_LANG (adjacency checks rather than broad
# lookback); the two tables intentionally use different inclusion criteria.
#
# Negation-context lookback tokens: appearances within N characters before keyword invalidate that match,
# preventing false emotion detection for '我不生气 / not angry / 화 안 나 / не злюсь'.
HEURISTIC_NEGATION_TOKENS_BY_LANG = {
    # Multi-character negations have low false positives; use broad lookback (_HEURISTIC_NEGATION_LOOKBACK characters before keyword).
    # zh includes common `不/没 + degree adverb` patterns, covering 2–3-character-separated negations missed by tight lookback
    # (such as `不是很 X / 不怎么 X / 没那么 X`).
    # Warning: `并不 / 並不` belongs to the modal table below, negating only the immediately following predicate;
    # a broad 14-character window would also erase later emotion in the same sentence
    # (observed: `我並不討厭而且覺得太棒` classified entirely emotionless).
    'zh': ('不太', '不是很', '不算很', '不那么', '不怎么',
           '没那么', '没怎么', '没什么'),
    'zh-TW': ('不太', '不是很', '不算很', '不那麼', '不怎麼',
              '沒那麼', '沒怎麼', '沒什麼'),
    # Warning: exclude `without`; like `sin / sem`, it is a **preposition** negating only its complement.
    # In `I am without doubt happy`, negation applies to `doubt`, not `happy`. Complements are open-ended,
    # so fixed-phrase exemptions cannot solve it (`without doubt` is only one example).
    'en': ('not ', ' no ', 'never ', 'neither ', 'nor ',
           "don't", "doesn't", "didn't", "won't",
           "isn't", "aren't", "wasn't", "weren't", "can't", "cannot"),
    'ja': ('ない', 'ません', 'なくて'),
    'ko': ('안 ', '안은', '안이', '못 ', '않', '없'),
    'ru': ('не ', 'нет ', 'никогда'),
    # Warning: synchronize additions with EMOTION_NEGATION_WORDS_BY_LANG: each table serves one
    # pipeline (this heuristic reads user text; label parser reads model labels). Updating only one
    # yields opposite answers for one sentence: `ni triste ni feliz` once gave label-parser
    # neutral but heuristic happy.
    # Warning: exclude `sin` / `sem` (=without); these **prepositions** negate only complements,
    # so `sin miedo y feliz` ('fearless and happy') negates `miedo`, not `feliz`.
    # Correct handling needs complement-scope analysis beyond this gate; fixed-phrase exemptions cannot cover
    # open-ended complements. Prefer missing `sin estar feliz` (current main behavior)
    # over interpreting affirmative sentences as negative.
    'es': ('no ', 'nunca ', 'jamás ', 'jamas ',
           'ni ', 'tampoco ', 'ninguno ', 'ningún ', 'ningun '),
    'pt': ('não ', 'nao ', 'nunca ', 'jamais ',
           'nem ', 'tampouco ', 'nenhum '),
}

# Modal compound negations: the whole word negates, and **only immediately before emotion words**.
# Separate from broad-lookback table, whose 14-character search
# wrongly erases unrelated emotion in `我不会唱歌也很开心` (observed and reverted).
# Strip trailing degree adverbs, then require adjacency before emotion word.
HEURISTIC_MODAL_NEGATIONS_BY_LANG = {
    'zh': ('不会', '不算', '不再', '未必', '不至于', '算不上', '谈不上', '说不上',
           '没什么好', '没什么可', '有什么好', '没什么', '有什么', '并不', '并非',
           # Bare `没有`: tight window is only 2 characters, so intervening degree adverbs (`我没有很开心`)
           # hide it. Strip adverbs before checking adjacency here to catch it.
           '没有', '并没有',
           # `难以` in `难以置信令人开心` modifies `置信`, not `开心`; like `并不`,
           # inability negation affects only the next predicate, so broad lookback would erase later emotion.
           '无法', '难以', '没办法', '没法', '并无', '毫无', '绝无',
           '不要', '不觉得', '不认为', '没觉得', '没有觉得', '没有在', '没有到'),
    'zh-TW': ('不會', '不算', '不再', '未必', '不至於', '算不上', '談不上', '說不上',
              '沒什麼好', '沒什麼可', '有什麼好', '沒什麼', '有什麼', '並不', '並非',
              '沒有', '並沒有',
              '無法', '難以', '沒辦法', '沒法', '並無', '毫無', '絕無',
              '不要', '不覺得', '不認為', '沒覺得', '沒有覺得', '沒有在', '沒有到'),
    # `nada / nenhum` as 'not at all' negate degree only for the **immediately following adjective**
    # (`nada feliz`); an intervening word changes the part of speech: in `no hay nada más feliz que...`,
    # `nada` is the noun 'nothing', making a superlative comparison expressing strong happiness.
    'es': ('nada',),
    'pt': ('nada',),
}

# Tight negation tokens count only within a few characters immediately preceding the keyword
# (_HEURISTIC_TIGHT_NEGATION_LOOKBACK). Special handling for single-character zh negations: `不/没/別/未`
# have high false positives (`不错/不思议/不具合/不愧/不仅/不可思议` are not negations), but remain
# essential as negators; accept when adjacent to emotion words (e.g. `不开心 / 不太烦`).
HEURISTIC_TIGHT_NEGATION_TOKENS_BY_LANG = {
    # Remove single-character zh `莫`: `莫名开心 / 莫名生气 / 莫名其妙` are common nonnegative expressions,
    # while actual negation (`莫怪 / 莫管`) is rare in modern Chinese; false positives exceed true positives.
    #
    # This table previously mixed `別 / 沒` into zh, the repository's sole Traditional coverage. Splitting by language
    # merely makes it symmetric with other tables; the flattened set remains identical
    # (`any(token in window)` matching is order-independent).
    'zh': ('不', '别', '没', '未', '勿'),
    'zh-TW': ('不', '別', '沒', '未', '勿'),
    # ko: colloquial Korean commonly joins negatives mid-sentence, such as `안좋아 / 안슬퍼 / 안화나 / 못좋아`.
    # Single `안/못` also appear in nonnegative words `안녕/안내/안전/안경/못이`, so use tight
    # lookback, counting negation only within a few immediately preceding keyword characters.
    'ko': ('안', '못'),
    'es': ('no',),
    'pt': ('não', 'nao'),
}

# Allowlist nonnegative fixed phrases during negation lookback: replace matching phrases in window with whitespace
# before negation-token matching, avoiding false negation from `not / 不 / не` in affirmative `not only / 不仅 / не только`
# (`not only happy` must remain happy).
HEURISTIC_NEGATION_BLOCKLIST_BY_LANG = {
    'en': ('not only', 'no doubt', 'no wonder'),
    # `别` family: `别` directly precedes emotion in `特别开心`, so tight negation would wrongly negate it,
    # giving '我今天特别开心' no score. These common words contain negator characters but are not negations.
    # `有没有` differs in direction but is similar: `有没有很开心` is rhetorical/exclamatory happiness; bare
    # `没有` is genuinely needed in the modal table (`我没有很开心`), so block false matches here.
    'zh': ('不仅', '不只', '不但', '不光', '有没有',
           '特别', '告别', '分别', '个别', '区别', '差别', '级别', '性别',
           '识别', '辨别', '送别', '离别', '道别', '差不多'),
    'zh-TW': ('不僅', '不只', '不但', '不光', '有沒有',
              '特別', '告別', '分別', '個別', '區別', '差別', '級別', '性別',
              '識別', '辨別', '送別', '離別', '道別', '差不多'),
    'ru': ('не только',),
    'es': ('no solo',),
    'pt': ('não só', 'nao so', 'não apenas', 'nao apenas'),
}

# Concessive/adversative conjunctions: when present in window, only text following them shares the keyword's clause.
# Prevent first-half negation leaking into the second half of contrasts such as 'not X but Y / 不是 X 而是 Y'.
HEURISTIC_CONTRAST_CONJUNCTIONS_BY_LANG = {
    'zh': ('但', '但是', '不过', '然而', '可是', '而是'),
    'zh-TW': ('但', '但是', '不過', '然而', '可是', '而是'),
    # Coordinating conjunctions also mark boundaries: `não cansado e feliz` negates `cansado`. Latin only:
    # Chinese `和/與` often joins objects sharing one negation (`不開心和難過`), so boundaries would misread it.
    'en': (' but ', ' however', ' yet ', ' though', ' instead', ' and '),
    'ja': ('けど', 'けれど', 'でも', 'しかし', 'だが'),
    # ko: `하지만/그러나/근데/대신` are independent conjunctions, but colloquial contrasts more often use bound endings
    # `-지만/-는데` (e.g. `슬프지 않지만 행복해`); include both.
    'ko': ('하지만', '그러나', '근데', '대신', '지만', '는데'),
    'ru': (' но ', ' однако', ' зато', ' а '),
    'es': (' pero ', ' aunque ', ' sin embargo', ' en cambio', ' y '),
    'pt': (' mas ', ' porém', ' porem', ' embora ', ' no entanto', ' em vez disso', ' e '),
}

# Model emotion-label aliases/synonyms normalize to five canonical classes.
# 'common' includes canonical English labels and common English synonyms.
EMOTION_LABEL_ALIASES_BY_LANG = {
    'common': {
        'happy': 'happy', 'happiness': 'happy', 'joy': 'happy', 'joyful': 'happy',
        'excited': 'happy', 'cute': 'happy', 'playful': 'happy',
        'sad': 'sad', 'sadness': 'sad', 'down': 'sad', 'upset': 'sad', 'depressed': 'sad',
        'angry': 'angry', 'anger': 'angry', 'mad': 'angry', 'annoyed': 'angry', 'irritated': 'angry',
        'surprised': 'surprised', 'surprise': 'surprised', 'shock': 'surprised',
        'shocked': 'surprised', 'astonished': 'surprised',
        'neutral': 'neutral', 'calm': 'neutral',
    },
    'zh': {
        '开心': 'happy', '高兴': 'happy', '兴奋': 'happy', '快乐': 'happy',
        '难过': 'sad', '伤心': 'sad', '失落': 'sad', '委屈': 'sad',
        '生气': 'angry', '愤怒': 'angry', '烦躁': 'angry', '恼火': 'angry',
        '惊讶': 'surprised', '震惊': 'surprised', '意外': 'surprised',
        '平静': 'neutral', '冷静': 'neutral', '中性': 'neutral', '普通': 'neutral',
    },
    # This table reads **model-output labels**, not user input. Models receiving Traditional prompts answer
    # in Traditional too; without this block, `驚訝` would fall through to neutral.
    'zh-TW': {
        '開心': 'happy', '高興': 'happy', '興奮': 'happy', '快樂': 'happy',
        '難過': 'sad', '傷心': 'sad', '失落': 'sad', '委屈': 'sad',
        '生氣': 'angry', '憤怒': 'angry', '煩躁': 'angry', '惱火': 'angry',
        '驚訝': 'surprised', '震驚': 'surprised', '意外': 'surprised',
        '平靜': 'neutral', '冷靜': 'neutral', '中性': 'neutral', '普通': 'neutral',
    },
    'ja': {
        '嬉しい': 'happy', 'うれしい': 'happy', '喜び': 'happy', '幸せ': 'happy', '楽しい': 'happy',
        '悲しい': 'sad', 'かなしい': 'sad', '悲しみ': 'sad', '寂しい': 'sad',
        '怒り': 'angry', '怒ってる': 'angry', '怒った': 'angry', '腹が立つ': 'angry',
        '驚き': 'surprised', '驚いた': 'surprised', '驚いてる': 'surprised', 'びっくり': 'surprised',
        '平穏': 'neutral', '穏やか': 'neutral', '落ち着いてる': 'neutral',
    },
    'ko': {
        '행복': 'happy', '행복해': 'happy', '행복하다': 'happy', '기쁨': 'happy', '신남': 'happy',
        '슬퍼': 'sad', '슬픈': 'sad', '슬픔': 'sad', '우울': 'sad', '우울함': 'sad',
        '속상해': 'sad', '서운해': 'sad',
        '화남': 'angry', '화난': 'angry', '분노': 'angry', '짜증남': 'angry',
        '놀람': 'surprised', '놀란': 'surprised', '놀랐어': 'surprised', '깜짝': 'surprised',
        '보통': 'neutral', '차분': 'neutral', '차분함': 'neutral', '평온': 'neutral',
    },
    'ru': {
        'радость': 'happy', 'счастье': 'happy', 'счастливый': 'happy', 'счастлива': 'happy',
        'доволен': 'happy', 'довольна': 'happy',
        'грустно': 'sad', 'грусть': 'sad', 'грустный': 'sad', 'грустная': 'sad',
        'печаль': 'sad', 'расстроен': 'sad', 'расстроена': 'sad',
        'злой': 'angry', 'злая': 'angry', 'злость': 'angry',
        'сержусь': 'angry', 'рассержен': 'angry', 'рассержена': 'angry',
        'удивлен': 'surprised', 'удивлена': 'surprised', 'удивление': 'surprised', 'шок': 'surprised',
        'нейтрально': 'neutral', 'спокойно': 'neutral', 'спокойный': 'neutral', 'спокойная': 'neutral',
    },
    'es': {
        'feliz': 'happy', 'alegre': 'happy', 'contento': 'happy', 'contenta': 'happy',
        'triste': 'sad', 'tristeza': 'sad', 'deprimido': 'sad', 'deprimida': 'sad',
        'enojado': 'angry', 'enojada': 'angry', 'enfadado': 'angry', 'enfadada': 'angry',
        'molesto': 'angry', 'molesta': 'angry',
        'sorprendido': 'surprised', 'sorprendida': 'surprised', 'sorpresa': 'surprised',
        'neutral': 'neutral', 'tranquilo': 'neutral', 'tranquila': 'neutral', 'calmado': 'neutral',
    },
    'pt': {
        'feliz': 'happy', 'alegre': 'happy', 'contente': 'happy', 'animado': 'happy', 'animada': 'happy',
        'triste': 'sad', 'tristeza': 'sad', 'deprimido': 'sad', 'deprimida': 'sad',
        'irritado': 'angry', 'irritada': 'angry', 'bravo': 'angry', 'brava': 'angry',
        'zangado': 'angry', 'zangada': 'angry',
        'surpreso': 'surprised', 'surpresa': 'surprised', 'chocado': 'surprised', 'chocada': 'surprised',
        'neutro': 'neutral', 'neutra': 'neutral', 'calmo': 'neutral', 'calma': 'neutral',
    },
}


def get_emotion_keywords_flat() -> dict:
    """Merge per-language emotion keywords into dict[emotion → tuple[keyword]] for flat heuristic matching."""
    merged: dict = {}
    for lang_map in EMOTION_KEYWORDS_BY_LANG.values():
        for emotion, words in lang_map.items():
            merged[emotion] = merged.get(emotion, ()) + tuple(words)
    # Cross-language deduplication: retain one copy when a term appears in multiple blocks (e.g. `haha` in en/pt),
    # or heuristic per-entry hit accumulation would score the same text repeatedly.
    return {emotion: tuple(dict.fromkeys(words)) for emotion, words in merged.items()}


def _flatten_lang_tuples(by_lang: dict) -> tuple:
    # dict.fromkeys deduplicates preserving order for the same reason: cross-language duplicates must not double-count.
    return tuple(dict.fromkeys(item for words in by_lang.values() for item in words))


def get_angry_attack_patterns_flat() -> tuple:
    return _flatten_lang_tuples(ANGRY_ATTACK_PATTERNS_BY_LANG)


def get_sad_vulnerable_patterns_flat() -> tuple:
    return _flatten_lang_tuples(SAD_VULNERABLE_PATTERNS_BY_LANG)


def get_happy_playful_patterns_flat() -> tuple:
    return _flatten_lang_tuples(HAPPY_PLAYFUL_PATTERNS_BY_LANG)


def get_heuristic_negation_tokens_flat() -> tuple:
    return _flatten_lang_tuples(HEURISTIC_NEGATION_TOKENS_BY_LANG)


def get_heuristic_tight_negation_tokens_flat() -> tuple:
    return _flatten_lang_tuples(HEURISTIC_TIGHT_NEGATION_TOKENS_BY_LANG)


def get_heuristic_modal_negations_flat() -> tuple:
    return _flatten_lang_tuples(HEURISTIC_MODAL_NEGATIONS_BY_LANG)


def get_emotion_keyword_false_friends_flat() -> tuple:
    return _flatten_lang_tuples(EMOTION_KEYWORD_FALSE_FRIENDS_BY_LANG)


def get_heuristic_negation_blocklist_flat() -> tuple:
    return _flatten_lang_tuples(HEURISTIC_NEGATION_BLOCKLIST_BY_LANG)


def get_heuristic_contrast_conjunctions_flat() -> tuple:
    return _flatten_lang_tuples(HEURISTIC_CONTRAST_CONJUNCTIONS_BY_LANG)


# ============================================================================
# Negation tables for model-label parser.
# ============================================================================
# EMOTION_LABEL_ALIASES_BY_LANG above defines literals denoting emotions; these three tables handle
# the converse: models sometimes answer with descriptions rather than five canonical labels (`{"emotion":
# "沒有生氣"}`). Aliases match substrings, requiring detection of negation around matches first,
# or the sentence's meaning is reversed.
#
# Previously hardcoded in system_router/emotion.py, these three tables conflicted with this file's stated
# centralized language-organized keyword/alias maintenance; move them together into the same
# per-language blocks + flattening-helper shape as above.

# Prefix negation occurs **before** matches (`不开心` / `not happy` / `не злюсь`).
EMOTION_NEGATION_PREFIXES_BY_LANG = {
    'zh': ('不是', '并不', '并非', '不太', '没那么', '没有', '并没有',
           '不会', '不算', '不再', '未必', '不至于', '算不上', '谈不上', '说不上',
           '不怎么', '没怎么',
           # If intervening text is not degree adverbs (`好 / 可 / 要 / 觉得 / 在 / 到`), stripping cannot reach it,
           # so include whole words. Warning: do not add `好` as a degree adverb: stripping it in `心情不好难过`
           # exposes `心情不`, wrongly treating 'in a bad mood, sad' as negated.
           '没什么好', '没什么可', '有什么好', '不要', '不觉得', '不认为',
           '没觉得', '没有觉得', '没有在', '没有到',
           # Single `无` requires the entire remainder to be an alias, missing `法` in `无法开心`.
           '无法', '难以', '没办法', '没法',
           '不', '没', '无', '非', '别'),
    # Traditional block is necessary, not optional: with Traditional aliases,
    # `沒有生氣` matches `生氣`, but Simplified-only `没有` would not recognize negation,
    # classifying 'not angry' as angry, worse than before adding Traditional aliases.
    'zh-TW': ('不是', '並不', '並非', '不太', '沒那麼', '沒有', '並沒有',
              '不會', '不算', '不再', '未必', '不至於', '算不上', '談不上', '說不上',
              '不怎麼', '沒怎麼',
              '沒什麼好', '沒什麼可', '有什麼好', '不要', '不覺得', '不認為',
              '沒覺得', '沒有覺得', '沒有在', '沒有到',
              '無法', '難以', '沒辦法', '沒法',
              '不', '沒', '無', '非', '別'),
    # Put `nada / nenhum` in prefixes, not standalone negations: **adjacency** requires whole negator
    # as the first word immediately followed by alias, distinguishing `nada feliz` ('not happy at all') from
    # `nada más feliz que` (superlative, very happy), where `más` intervenes.
    'es': ('nada',),
    'pt': ('nada',),
    'ko': ('안', '아니', '못'),
    'ru': ('не', 'нет', 'никогда'),
}

# Keyword false friends: fixed phrases contain emotion keywords but do not express those emotions as whole words.
# Unrelated to negation: these sentences contain no negator; the keyword itself is polysemous.
#
# Traditional `生氣` means both anger and vitality. After adding it to angry keywords,
# `這幅畫充滿生氣` ('this painting is full of life') became angry. Heuristics are the sole
# emotion source without model results, so angry directly changes character reactions.
#
# Warning: deliberately **exclude** `有生氣`: Taiwanese Mandarin `有 + verb` marks perfective (`他有生氣` = he got angry),
# and including it would erase genuine anger. Written `活潑有生氣` still misclassifies, but this direction
# is less harmful, and Traditional users are this PR's audience.
EMOTION_KEYWORD_FALSE_FRIENDS_BY_LANG = {
    # Second false-friend class: a word itself is not emotional, but joining it to the **next word** creates
    # a cross-boundary keyword: `困難` + `過程` contains `難過`. Substring matching has no word boundaries,
    # so remove the complete left word.
    # Warning: **reverse risk** of left-word removal: if that word can precede a **real** keyword, stripping also eats
    # its beginning. Removed `為難`: it also spans `因為` + `難過`,
    # so stripping erases `我因為難過不想說話`; likewise `苦難` (`痛苦難過`).
    # The remaining four have no common words ending in `困/艱/災/劫` before `難過`.
    'zh': ('充满生气', '生气勃勃', '生气蓬勃', '毫无生气', '了无生气', '死气沉沉',
           '困难', '艰难', '灾难', '劫难',
           # `X生` + `气Y`: 学生+气质 / 陌生+气息 / 发生+气爆 / 产生+气泡.
           # `生` and `气` are frequent characters, creating an open cross-product; collect left words only.
           # Warning: reverse-collision checked individually; remove `一生/先生/人生/医生`: in `他一生气就摔东西`,
           # `他先生气再说话`, `那人生气了`, `那医生气坏了`, the left character is independent,
           # so stripping the whole word erases real anger. Remaining entries have no common single-character + 生气 reading.
           '学生', '陌生', '发生', '产生', '天生', '卫生',
           '花生', '养生', '野生', '出生', '终生', '毕生',
           # Newly added `气得/气坏` shifts collisions to the other side: `语气`+`得体`, `口气`+`得罪`,
           # `天气`+`得看`, `空气`+`坏了`. All four passed reverse checks (`语/口/天/空`
           # cannot independently precede `气得`); deliberately exclude `脾气`, since `他脾气坏` really expresses anger.
           '语气', '口气', '天气', '空气'),
    'zh-TW': ('充滿生氣', '生氣勃勃', '生氣蓬勃', '毫無生氣', '了無生氣', '死氣沉沉',
              '困難', '艱難', '災難', '劫難',
              '學生', '陌生', '發生', '產生', '天生', '衛生',
              '花生', '養生', '野生', '出生', '終生', '畢生',
              '語氣', '口氣', '天氣', '空氣'),
}


# Standalone negations: match tokens, not substrings.
EMOTION_NEGATION_WORDS_BY_LANG = {
    # List contractions separately: tokenizer now retains apostrophes, but include apostrophe-free forms such as `isnt` too.
    # `without` is like `sin / sem`; see broad-lookback explanation above.
    'en': ('not', 'no', 'never', 'neither', 'nor',
           "isn't", "aren't", "wasn't", "weren't", "don't", "doesn't", "didn't",
           "won't", "can't", 'cannot', 'isnt', 'arent', 'wasnt', 'werent', 'dont', 'doesnt', 'didnt',
           'wont', 'cant'),
    # Spanish previously worked accidentally via English `no`; Portuguese had none.
    # Warning: this table serves label parser only, while HEURISTIC_NEGATION_TOKENS_BY_LANG serves heuristics only.
    # Keep inclusion criteria synchronized, or the same sentence yields opposite answers across pipelines.
    # As above, exclude `sin` / `sem`: prepositions negate only complements.
    'es': ('no', 'nunca', 'jamás', 'jamas', 'ni', 'tampoco',
           'ninguno', 'ningún', 'ningun'),
    'pt': ('não', 'nao', 'nunca', 'jamais', 'nem',
           'tampouco', 'nenhum'),
    'ko': ('안', '아니', '못', '않', '아니다', '아닌', '아님'),
    'ru': ('не', 'нет', 'никогда'),
}

# Degree adverbs between negation and emotion (e.g. `怎麼` in `不怎麼開心`).
#
# English token-based lookback spans three words, naturally recognizing `not very happy`; Chinese without punctuation
# is one string without word boundaries. A window sees strings such as `不怎麼`, so `endswith('不')`
# is false, incorrectly labeling `不怎麼開心` happy, reversing meaning. Stripping trailing degree adverbs before
# negation checks is the Chinese counterpart.
#
# Desirable side effect: `特別` is itself a degree adverb; adding it strips `特別開心`'s window empty,
# avoiding false negation from single-character `別`.
EMOTION_NEGATION_DEGREE_ADVERBS_BY_LANG = {
    'zh': ('怎么', '那么', '什么', '这么', '那样', '非常', '特别', '十分', '相当',
           '比较', '有点', '有些', '真的', '真正', '超级', '一直', '很', '太', '超',
           '挺', '蛮', '多',
           '更', '最', '真'),
    'zh-TW': ('怎麼', '那麼', '什麼', '這麼', '那樣', '非常', '特別', '十分', '相當',
              '比較', '有點', '有些', '真的', '真正', '超級', '一直', '很', '太', '超',
              '挺', '蠻', '多',
              '更', '最', '真'),
}

# Suffix negation: Korean-specific bound endings (`슬프지 않아`); other languages lack corresponding forms.
# Suffix exceptions: these strings **start** with suffix entries but are not negation overall.
# `ないし` means 'or'; `悲しいないし平穏` coordinates, not negates. Substring matching cannot distinguish,
# so inspect immediately following characters after a match.
EMOTION_NEGATION_SUFFIX_EXCEPTIONS_BY_LANG = {
    # `不了` in `開心不了解你為什麼生氣` belongs to `不了解`, not 'unable to be happy'.
    # Especially important: negating `開心` leaves `生氣` winning in the same sentence, producing the opposite emotion.
    'zh': ('不了解', '不了了之'),
    'zh-TW': ('不了解', '不了了之'),
    'ja': ('ないし', 'ないしは'),
}


EMOTION_NEGATION_SUFFIXES_BY_LANG = {
    # Chinese postposed negation follows **after** emotion (`開心不起來`). Require the entire preceding
    # span to look like an alias, avoiding effects on other components in the clause.
    # `不了` is a verb-complement construction (`开心不了` = unable to feel happy); `才怪 / 个屁 / 个头` are colloquial trailing
    # rebuttals. All require adjacency to emotion, leaving other clause components unaffected.
    'zh': ('不起来', '不下去', '不出来', '不了', '才怪', '个屁', '个头'),
    'zh-TW': ('不起來', '不下去', '不出來', '不了', '才怪', '個屁', '個頭'),
    # Japanese negation is trailing kana. Adding **identical Chinese/Japanese kanji** `興奮 / 憤怒 / 傷心 / 可愛`
    # to Traditional aliases allowed Japanese sentences to match for the first time, exposing this gap.
    # Warning: `ない` is broad; Japanese has nonnegative `切ない / 情けない / もったいない`. Currently
    # aliases omit them, so no conflict, but future inclusion would negate them with their own `ない`.
    # Also `_has_heuristic_negation_after` anchors immediately at keyword end, so
    # `可愛` is followed by `くない`, not `ない`; include both.
    # Warning: per-match suffix must be **adjacent** to alias (startswith from alias end), so polite forms
    # cannot include only final `ません`: after the alias in `興奮していません`, the whole suffix is
    # `していません`; without intervening `してい` in table nothing matches. Include full composite forms.
    # Conversely include only forms that **can follow aliases directly**: no verb te-forms (`ていません`, etc.)
    # appear here because no aliases accept them. Deletion mutations verified each entry is active.
    'ja': ('くない', 'くなかった', 'じゃない', 'ではない', 'じゃなかった',
           'ではありません', 'じゃありません',
           'くありません', 'くありませんでした',
           'ではありませんでした', 'じゃありませんでした', 'ではなかった',
           'しない', 'していない', 'してない',
           'しなかった', 'していなかった', 'してなかった',
           'していません', 'してません', 'しておりません', 'しません',
           'しませんでした', 'していませんでした', 'せず',
           # Te-form continuation and inserted particles: `幸せじゃなくて` / `意外でもない` remain
           # adjacent to aliases, so table additions cover them.
           'じゃなくて', 'くなくて', 'ではなく', 'しなくて',
           'でもない', 'くもない', 'くはない',
           # Formal-noun negation: `嬉しいわけじゃない` / `腹が立つことはない`.
           'わけじゃない', 'わけではない', 'ことはない', 'はずがない',
           'ません', 'ない'),
    'ko': ('지 않', '지않', '지 않아', '지않아', '지 않다', '지않다', '지 않음', '지않음',
           '지 못', '지못', '지 못해', '지못해', '지 못하다', '지못하다',
           '않', '않아', '않다', '않음', '아냐', '아니야', '아니다', '아닌', '아님'),
}


def get_emotion_negation_prefixes_flat() -> tuple:
    return _flatten_lang_tuples(EMOTION_NEGATION_PREFIXES_BY_LANG)


def get_emotion_negation_words_flat() -> tuple:
    return _flatten_lang_tuples(EMOTION_NEGATION_WORDS_BY_LANG)


def get_emotion_negation_suffix_exceptions_flat() -> tuple:
    return _flatten_lang_tuples(EMOTION_NEGATION_SUFFIX_EXCEPTIONS_BY_LANG)


def get_emotion_negation_suffixes_flat() -> tuple:
    return _flatten_lang_tuples(EMOTION_NEGATION_SUFFIXES_BY_LANG)


def get_emotion_negation_degree_adverbs_flat() -> tuple:
    return _flatten_lang_tuples(EMOTION_NEGATION_DEGREE_ADVERBS_BY_LANG)



def get_emotion_label_aliases_flat() -> dict:
    """Merge per-language aliases into dict[alias → canonical], used by _normalize_emotion_label."""
    merged: dict = {}
    for lang_map in EMOTION_LABEL_ALIASES_BY_LANG.values():
        merged.update(lang_map)
    return merged
