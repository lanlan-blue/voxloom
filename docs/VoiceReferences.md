# 中文角色试听指南

先用自己的声音录一句 **「咦？最后一块小饼干，怎么跑到你口袋里啦？」**，再把这段录音拖进织声的「文件变声」。每次换一个预设，听同一段里的「咦」「饼干」和句尾的「啦」。下面的链接会打开外部网站，表里的试读和调音建议由织声整理。

## 熊大、熊二、奶龙和奶娃

想快速对照声音，可以在 [LinkAI 试听页](https://link-ai.tech/voices) 搜「熊二 2.0」和「奶气萌娃 2.0」，点播放按钮。奶龙可参考第三方项目的 [Model/reference.wav](https://github.com/pengyichen2026/NaiLong-Voice-Clone/blob/main/Model/reference.wav)。

| 角色 | 去哪里听 | 试读时可以这样演 |
| --- | --- | --- |
| 熊大 | [央视网《甜蜜的战斗》](https://tv.cctv.com/2014/12/23/VIDE1419341591963141.shtml) 和 [Fish Audio 合成对白示例](https://fish.audio/zh-CN/m/63704acdde20400d84ecc4113e2be378/) | 「熊二」喊得有力些，「你搁这儿瞅啥呢」连着说，最后一句下压。 |
| 熊二 | [央视网《甜蜜的战斗》](https://tv.cctv.com/2014/12/23/VIDE1419341591963141.shtml) 看熊二给熊大报信，再到[百度智能云音色库](https://cloud.baidu.com/doc/RTC/s/dme13dmvf) 搜 `1000009` 试听合成版 | 「咦」拖长一点，「最后一块」连起来说，最后的「啦」往上挑。先把共振峰往左调，听不清字头就往回调。 |
| 奶龙 | [哔哩哔哩《奶龙》第 151 话](https://www.bilibili.com/bangumi/play/ep478767) 和[第 1 话](https://www.bilibili.com/bangumi/play/ep453031) 可看角色短片，另有[第三方文字合成演示](https://github.com/pengyichen2026/NaiLong-Voice-Clone) | 「咦」收得短，停一拍再说「最后一块」，「口袋」两个字圆着嘴强调。声音发尖时先减一点明亮度。 |
| 奶娃 | 在[百度智能云音色库](https://cloud.baidu.com/doc/RTC/s/dme13dmvf) 搜 `1000000`「呆萌奶娃」和 `1000214`「可爱萌宝」，点各自的试听音频 | 轻轻起声，「小饼干」一个字一个字说，尾音放软。先轻微升调，混响调低，留意「小」的齿音。 |

熊二的句尾处理可参考[方特刊载的配音采访《深圳“熊”孩子》](https://fantawild.com/newslist/show/15011.htm)。配音演员张秉君谈到自己借用了内蒙古和东北的语调特点。奶娃在这里指一类童声，可以用不同样音挑选喜欢的音色。

## 再换几组声音听听

- [央视网《动漫世界》](https://tv.cctv.com/2013/01/31/VIDE1365308892267657.shtml)开头的《派大星变大人》可对比慢吞吞的低腔和海绵宝宝的明亮高腔。
- 在[《蜡笔小新》第一季中文版](https://www.bilibili.com/bangumi/play/ep109276)里留意句尾停顿和向下滑的鼻音。

- [央视网《羊年喜羊羊》](https://tv.cctv.com/2016/07/20/VIDEjz9FEgKE5QRXH8Md4Prb160720.shtml) 里找喜羊羊、懒羊羊和灰太狼。试着用同一音高，分别把「饼干」说得利落、拖沓、气急败坏。
- [央视网《我从哪里来》](https://tv.cctv.com/2019/04/23/VIDEjHYMMP7YuPWIw2CafJix190423.shtml) 里对比大头儿子、小头爸爸和老头爷爷，听听不同年龄的说话速度和停顿。
- 在[阿里云发音人表](https://help.aliyun.com/zh/avatar/avatar/developer-reference/dvh-speakers) 搜「马树」「悦儿」对比儿童剧男女声，搜「大虎」「翠姐」听东北话，搜「知伦」「知飞」对比悬疑和激昂的解说。
- 在[腾讯云音色列表](https://cloud.tencent.com/document/product/1073/92668) 找「云小朵」「智小虎」「智萌」「智甜」，或回到[百度智能云](https://cloud.baidu.com/doc/RTC/s/dme13dmvf) 试「小猪佩奇」「老奶奶」「剑影游侠」「活力少年」。用浏览器的 ⌘ F 查找名字或编号最快。

## 哪些声音能直接用

[本机 AI 声线](AI.md)使用通用语音转换模型。若有获准使用的单人语音，可通过「AI 变声」绑定到角色。绿色 AI 标记表示已启用。未绑定时，卡片使用内置 DSP 参数。

织声的预设在本机处理你说的话。动画链接用于欣赏原片，云服务的样音用于对比，数字编号仅在对应平台有意义。这里没有收录原片声轨或云端样音，也未查到这些页面明确允许随本项目公开分发相关角色录音。

第三方[奶龙模型卡](https://huggingface.co/pengyichen/NaiLong-Voice-Clone) 标注 MIT，提供的是 GPT-SoVITS 文字转语音模型。织声的麦克风效果链无法直接加载这套模型。模型卡未说明原动画方对声轨再分发的授权情况，项目也未打包这些权重。
