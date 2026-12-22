# 실사용 기록 4건

2026년 12월 22일 네모 0.9.8에서 직접 캡처한 네 장이에요. 세 장은 자동으로 추적을 시작했고, 유튜브 영상은 제가 허용한 뒤에 조회했어요. **미리 알림의 ‘네모의 발견’에 네 건이 남았고, 시간을 지정한 알림이나 캘린더 일정은 생기지 않았어요.**

## 캡처부터 저장까지

‘캡처’의 링크는 제가 본 화면의 출처예요. ‘저장 결과’의 링크는 네모가 조사한 자료로 연결돼요. 시각은 한국 기준이고, 웹 요청은 관심사를 알아낸 뒤 첫 소식 조사에서 보낸 횟수예요.

| 순서 | 캡처 | 추적 시작과 판단 근거 | 웹 요청 | 저장 결과와 일정 처리 |
| --- | --- | --- | --- | --- |
| 1 | [우사기 그림](https://encrypted-tbn0.gstatic.com/images?q=tbn:ANd9GcQ23jKjGzUpCbqBomlQ-41mtxbTOjmzWjNE7d84-akqAg&s=10) | 15:19:40 자동<br>글자가 없어 눈썹과 볼 무늬를 공식 상품 그림과 비교 | 6회 | 15:21:12 [《치이카와》 138화 시청 링크와 공개 기한](https://www.youtube.com/watch?v=oGSB_BJbcXo)<br>공개 기한은 메모에 남기고 시간 알림은 보류 |
| 2 | [BMW X5 이미지 검색](https://www.google.com/search?q=x5&udm=2) | 15:19:51 자동<br>사진 일부를 확대해 세대가 다른 X5를 차종 단위로 추적 | 2회 | 15:21:12 [전기차 iX5의 800V 충전과 양방향 충전 소식](https://www.bmwgroup.com/en/news/general/2026/the-new-bmw-x5.html)<br>국내 출시일과 인증 주행거리는 다음에 다시 확인 |
| 3 | [국립중앙박물관 특별전 포스터](https://www.instagram.com/p/DfoX6CmEjaf/) | 15:19:59 자동<br>박물관 계정과 포스터에서 《마리 앙투아네트 스타일》을 확인 | 3회 | 15:21:12 [1월 16~31일 관람권 예매 안내](https://www.museum.go.kr/MUSEUM/contents/M0202010000.do?act=current&exhiSpThemId=3763677&listType=list&menuId=&schM=view)<br>예매 시각을 원문과 대조하지 못해 시간 알림은 보류 |
| 4 | [유튜브 연말 선물 영상 14분 15초](https://youtu.be/JSSeRwunfDI?t=855) | 15:22:33 직접 허용<br>영상 제목과 채널을 알아본 뒤 사용자에게 추적 여부를 질문 | 2회 | 15:23:17 [원이 채널 장기 휴재 공지](https://www.youtube.com/channel/UCWpY0eSJtyO-qNAPbKFRSSg)<br>영상 속 리센느의 공연이 궁금했지만 채널을 추적. 복귀일은 미정 |

## 미리 알림에서 본 결과

[![네모의 발견에 모인 특별전 예매, iX5 충전, 우사기 출연 영상, 원이 채널 휴재 소식](../docs/assets/reminders.png)](../docs/assets/reminders.png)

실제 미리 알림 화면에서 제목, 요약, 마지막 업데이트 시각만 발췌했어요. 내부 식별자와 개인 목록은 뺐어요. 화면에는 조회한 시각이, 아래 기록의 `FINDING`에는 앱이 저장을 확인한 시각이 남아요.

[앱 기록 발췌](observed.json)에는 한 장을 한 건으로 묶어 도구와 처리 순서, 출처, 다음에 확인할 내용을 담았어요. `FOUND`는 자동 식별, `REVIEW`와 `ARM`은 사용자 확인 요청과 허용을 뜻해요. `HOLD`는 일정 보류, `QUIET`은 새 일정이 필요 없다는 판단이에요.

네 건 모두 [추적 목록](../docs/assets/tracking.png)에 12월 23일 다음 조회가 잡혔어요. 우사기는 새 회차와 [마스코트 재고](https://chiikawamarket.jp/collections/preorder/products/4571609408710-01), BMW X5는 [국내 사양과 출시 일정](https://www.bmw.co.kr/ko/all-models/x-series/suv/bmw-x5.html), 특별전은 잔여석과 휴관일, 유튜브는 채널 복귀 공지를 다시 확인할 예정이었어요.

### 재현과 검사

당시 앱에 기록된 결과라 시간이 지나면 같은 링크에서 보이는 내용이 달라질 수 있어요. [재현 스크립트](../scripts/replay.py)는 고정한 가상 공지로 동작을 검사해요. [재현 결과](replay.json)와 [자동 검사 기록](checks.txt)은 실사용 건수에서 제외했어요. 검사 대상 파일은 [SHA-256 목록](source.sha256)에서 확인할 수 있어요.
