# 테스트·데이터·DB 작업 규칙

## 1. 적용 범위

오늘식(ONEULSIK)의 식사 입력 회귀 테스트, 음식 데이터 파일, 음식 DB(`FoodCatalog.sqlite`)를 다룰 때의 규칙이다.
Git 이슈·브랜치·커밋·PR 규칙은 `Docs/GitWorkflow.md`를 따른다.

| 대상 | 위치(앱 폴더 기준) |
| --- | --- |
| 회귀 케이스 | `ONEULSIKTests/MealRegressionCases.json` |
| 테스트 코드 | `ONEULSIKTests/` (가짜 해석기: `Support/FakeMealFoodInterpreter.swift`) |
| 전체 테스트 실행 | `Scripts/run_tests.sh`(하나씩 차례로 실행, 6절 "전체 테스트 실행 방식") |
| 테스트 보고서 | `TestReports/YYYY-MM-DD_HHMM.md` |
| 메뉴 커버리지 점검 | `Scripts/check_menu_coverage.py`, `Docs/MenuCoverage.txt` |
| 대표 분량 연결 점검 | `ONEULSIKTests/PortionLinkTests.swift`(앱이 고르는 항목에 대표 분량이 붙는지) |
| 대표 분량 음식 전체 점검(L03) | `ONEULSIKTests/PortionAuditTests.swift`, 기준선 `ONEULSIKTests/PortionAuditBaseline.json`(규칙: `Docs/FoodResolution.md`) |
| 음식 DB 1인분 중량 점검(L04) | `ONEULSIKTests/DishServingTests.swift`(보고만 함: 대표 분량표·참고표와 20% 넘게 다른 음식, 1인분 상한으로 안 쓰는 값) |
| 음식 DB 1인분 중량 데이터 | `ONEULSIK/Resource/Data/DishServings.json`(생성: `Scripts/build_dish_servings.py <식약처 음식 DB xlsx>`, `--check`로 다시 만든 결과와 같은지 확인) |
| 종류 기준 추정 데이터(#63 4b) | `ONEULSIK/Resource/Data/CategoryEstimates.json`(생성: `Scripts/build_category_estimates.py <식약처 음식 DB xlsx>`, `--check`로 확인. 식품대분류별 브랜드 없는 '음식' g 자료의 100g당 가운데 값과 1인분 값(100g당 × 1인분 무게)의 가운데 값, mL 자료는 넣지 않음, 음료·장류·양념·젓갈·장아찌 제외. 분류별 종류 분류 예시 `examples`와 0 예시 `unknownExamples`도 이 스크립트가 넣음, #65) |
| 한 끼 메뉴 끝말 묶음 추정(#71 4d) | `ONEULSIK/Resource/Data/MealSuffixEstimates.json`(생성: `Scripts/build_meal_suffix_estimates.py apply`, `check`로 확인, `report`로 뺀 끝말 확인. 대상 끝말·최소 제품 수(30)·끝말 앞 최소 글자 수(2)는 JSON settings) |
| 업체 제품 이름 끝말 가운데 값 참고표(#65 4c) | `FoodReferences.json`의 리조또·핫바·컵밥·부리또·포케·가츠동·오코노미야키·제육도시락 항목(생성: `Scripts/build_suffix_product_references.py apply`, `check`로 확인, `report`로 묶음·뺀 제품 확인. `validate_food_references.py`가 다시 계산해 검사. `build_dish_order_aliases.py`는 이 항목의 가운데 값을 다시 계산하지 않음) |
| 검색 정확도 평가 세트(#53) | `ONEULSIK/Resource/Evaluation/EvaluationSet.json`(앱 번들에 넣어 Debug 실기기 평가에서도 읽음) |
| 평가 실행(시뮬레이터, 가짜 해석기) | `Scripts/run_eval.sh` → `TestReports/YYYY-MM-DD_HHMM_eval.md`(회귀 테스트 합계와 따로, 기대와 달라도 실패로 치지 않음) |
| 평가 실행(실기기, 기기 안 AI) | Debug 빌드 설정 > 전시 > 평가 세트 실행(식사 기록 저장 없음, 전체 복사). 실행기: `ONEULSIK/Services/MealEvaluation.swift` |
| 데이터 검사 CI(#91) | 저장소 루트 `.github/workflows/data-checks.yml`(6절) |
| 음식 데이터 파일 | `ONEULSIK/Resource/Data/*.json` |
| 음식 DB | `ONEULSIK/Resource/Data/FoodCatalog.sqlite` |

## 2. 실패 사례를 받았을 때

1. 사례를 케이스 JSON에 먼저 추가하고 `run_tests.sh`로 실패를 확인한다.
2. 기대값이 정해지지 않았거나 기획 판단이 필요하면 코드를 고치기 전에 사용자에게 묻는다.
3. 비슷한 사례끼리 원인 단위(파싱, 정규화·별칭, 검색·정렬, 분량, 수식어 등)로 묶어 고친다.
   사례 하나씩 따로 고치지 않는다.
4. 음식별 예외, 별칭, 단위, 수식어는 코드가 아니라 `Resource/Data`의 데이터 파일에 둔다.
   코드는 데이터를 읽어 적용하는 일반 규칙만 가진다.
5. 고친 뒤 `run_tests.sh`로 전체 테스트를 돌려 `TestReports/`에 보고서를 남긴다.
   작업을 커밋으로 나누면 커밋마다 보고서를 남긴다.
6. 사례별 결과(전후 비교)와 변경 이유를 보고한다.

## 3. 기대값

- 기대값은 기준을 바로잡는 경우에만 바꾼다. 통과시키려고 기대값을 낮추거나 넓히지 않는다.
- 기대값을 바꾸면 커밋 메시지에 이유와 바꾼 케이스 목록을 적는다.
- 가짜 해석기가 정한 분량(케이스의 `llm.portion`)에서 나온 숫자는 기대값의 근거로 쓰지 않는다.
  연결된 항목의 종류, 이름, 단위, 분량·열량 범위처럼 앱 규칙이 정하는 결과를 기준으로 적는다.
- 아직 못 푸는 케이스는 기대값을 그대로 두고 "알려진 실패"로 따로 표시한다.
  케이스의 `note`에 이유를 적고, 보고할 때 새로 생긴 실패와 구분한다.

### 평가 세트(#53)

- 앞으로 검색·분량·영양 결정을 고칠 때 정확도가 나아졌는지 비교하는 기준이다. 고치기 전후로 `Scripts/run_eval.sh`를 돌려
  요약(맞음 비율, 경로별 개수, 범위 밖·항목 다름 목록)을 비교한다.
- 기대 결과는 DB 자료·참고표·대표 분량·음식 DB 1인분 중량·공공 자료를 근거로 적고(`basis`), 근거가 약하거나 판단이 갈리면
  `confidence`를 "검토 필요"로 둔다. 회귀 케이스와 같이 결과를 맞추려고 기대 범위를 넓히지 않는다.
- 2026-12-07에 "검토 필요" 항목을 사용자 결정으로 모두 "확실"로 확정했다(`basis` 끝 "(2026-12-07 사용자 결정)").
  이 확정 세트의 결과가 확정 기준선이다.
- 앞으로 기대값은 결과에 맞춰 바꾸지 않는다. 기준 자체를 바로잡을 때만 바꾸고, 바꾼 이유와 날짜를 그 항목의 `basis`에 남긴다.
  앱이 아직 못 푸는 해석(예: 곱빼기)은 기대값을 그대로 두고 틀린 결과로 센다.
- 시뮬레이터 결과는 가짜 해석기 기준이다(분량 추정 없음, AI 영양 추정은 가짜 값이라 "판정 보류"). 실기기 결과와 구분해 적는다.

## 4. 화면 문구와 저장 문자열

- 데이터 파일에서 화면에 보이는 문구는 `displayText`(또는 `rawDisplayText`), 결정 날짜·출처 메모 같은
  내부 근거는 `basisNote`처럼 별도 필드에 둔다. 앱은 화면용 필드만 화면에 쓴다.
- 기록에 저장되는 문자열(`MealRecord.nutritionSource` 등)도 사용자에게 보여도 되는 문구만 쓴다.
- 날짜, "결정", "내부 기준", "대표값:" 같은 내부 용어가 화면 문구나 저장 문자열에 들어가면 실패하는
  테스트(`DisplayTextTests`, `StoredSourceTests`)를 유지한다. 화면용 필드를 새로 만들면 검사 대상에 추가한다.
- SwiftData 모델(`MealRecord`)에는 버전 스키마가 없다. 필드를 추가하거나 바꿔야 하면 구현 전에 사용자에게 알린다.

## 5. 음식 DB

- `FoodCatalog.sqlite`는 `Scripts/`의 스크립트로만 바꾼다. 직접 SQL로 고치거나 다른 도구로 편집하지 않는다.
  - 처음부터 만들기: `build_food_catalog.py`
  - 기존 DB에 덧붙이기: `add_package_weights.py`(제품 총중량, 식품 분류 코드)
- 스크립트는 실행 전후 기존 열과 영양 열의 해시를 비교하고, 같을 때만 DB를 교체한다.
- DB 크기는 100MiB(104,857,600바이트) 미만으로 유지한다. 열을 추가하기 전에 크기를 먼저 측정하고,
  넘을 것 같으면 쓰지 않는 열·인덱스 정리 방안을 먼저 보고한다.
- 바이너리라 커밋할 때마다 저장소가 커지므로 DB 변경 커밋은 작업당 한 번만 한다.
- 원본 엑셀은 저장소에 넣지 않는다. 사용한 파일의 SHA-256을 `Docs/FoodCatalogImport.json`에 기록하고,
  같은 원본인지는 SHA-256으로 확인한다.
- 원본 파일 경로가 필요하면 사용자에게 묻는다.

## 6. 검증 구분

- 테스트는 실제 Apple Intelligence 대신 가짜 해석기로 실행한다. 이 결과는 "실기기 미확인"으로 표시한다.
- 실기기에서 확인한 결과는 기기, 날짜, 입력, 화면 결과를 따로 적는다.
- 실행하지 않은 검증은 통과했다고 쓰지 않는다. 화면 배치처럼 테스트로 확인하기 어려운 항목은
  확인 방법(시뮬레이터 스냅샷 등)과 미확인 범위를 함께 적는다.

### 전체 테스트 실행 방식(#93)

- `run_tests.sh`는 `-parallel-testing-enabled NO`로 테스트를 하나씩 차례로 돌린다. 병렬로 돌리면 대부분 `@MainActor`인
  무거운 표 검사(L01~L04, R01 등)와 화면 테스트가 메인 스레드를 두고 다퉈, 혼자 1초면 끝나는 CF08·SL12·C03가 부하에 따라
  시간 초과로 실패했다.
- 화면 테스트가 시간 초과로 실패하면 대기 시간을 늘리지 말고, 먼저 병렬로 돌았는지와 보고서의 load average를 확인한다.
  Xcode에서 직접 돌리면 기본값이 병렬이라 결과가 다를 수 있다.
- 화면 테스트에서 다음 동작은 앞 화면의 전환이 끝난 뒤 한다. Z03은 push 전환 중에 바로 확정해서 부하와 관계없이 가끔
  실패했다(혼자 돌려도 30번 중 3번). 가끔 실패하는 테스트는 `-only-testing`과 `-test-iterations`로 그 테스트만 반복해 확인한다.
- 병렬을 끄면 복제본이 아니라 지정한 시뮬레이터에서 바로 돈다. 꺼져 있으면 스크립트가 켜고, 끝난 뒤에는 켜 둔 채로 둔다.
  같은 시뮬레이터에서 `run_eval.sh`나 다른 테스트를 동시에 돌리지 않는다(`SIMULATOR`로 다른 기기를 지정).

### 보고서 개수(#93)

- 보고서 합계는 xcodebuild와 같은 방식으로 센 테스트 수다(인자가 있는 테스트는 인자마다 하나). "검사 기록" 열은 `report()`가
  남긴 줄 수로, 한 테스트가 여러 줄을 남기기도 해서 테스트 수와 다를 수 있다. #93 전 보고서의 합계는 이 기록 수다.
- `report()`를 쓰지 않는 테스트는 "보고서 기록 없는 테스트"에 xcresult의 결과로 나온다. 환경 변수가 없어 건너뛴 테스트는
  합계에 넣지 않고 "건너뜀"으로만 적는다.
- "테스트 개수 확인"은 보고서 합계를 xcresult의 실제 통과·실패 수와 비교한다. 경고가 있으면 결과를 보고하기 전에
  적힌 테스트를 확인한다(예: 기록을 남기기 전에 오류로 끝난 테스트, 돌지 않은 케이스).
- 인자가 있는 테스트는 인자마다 서로 다른 ID로 `report()`를 한 번 부른다. 그래야 개수가 맞는다.

### 데이터 검사: CI와 로컬(#91)

main으로 가는 PR과 main push마다 GitHub Actions(`ubuntu-latest`, 파이썬 3.11)가 데이터 스크립트를 검사한다.
Actions 탭의 "데이터 검사"에서 수동으로도 돌릴 수 있다. 앱 폴더에서 같은 명령을 돌리면 로컬에서 재현된다.

| CI 검사 | 로컬에서 같은 명령 |
| --- | --- |
| 참고표 | `python3 -B Scripts/validate_food_references.py` |
| 어순 별칭 | `python3 -B Scripts/build_dish_order_aliases.py check` |
| 업체 제품 끝말 참고표 | `python3 -B Scripts/build_suffix_product_references.py check` |
| 한 끼 메뉴 끝말 묶음 | `python3 -B Scripts/build_meal_suffix_estimates.py check` |
| 대표 분량표 비교(정보만, 실패로 하지 않음) | `python3 -B Scripts/dump_food_portions.py compare origin/main` |

- CI가 실패하면 빨간 단계의 명령을 로컬에서 돌려 오류를 확인하고, `Docs/FoodReferences.md`의 데이터 수정 규칙대로 고친다.
- 대표 분량표 비교 결과는 실행 화면의 job summary에 나온다. 분량을 바꾸지 않은 PR인데 차이가 있으면 원인을 확인한다.

CI에서 돌지 않아 로컬이나 기기에서 돌리는 것:

- 저장소 밖 원본 파일이 필요한 검사
  - `python3 -B Scripts/build_dish_servings.py <식약처 음식 DB xlsx> --check`(openpyxl 필요)
  - `python3 -B Scripts/build_category_estimates.py <식약처 음식 DB xlsx> --check`(openpyxl 필요)
  - `python3 -B Scripts/build_guide_representatives.py <2013.pdf> --check`(poppler 필요)
- 전체 테스트(`Scripts/run_tests.sh`), 평가(`Scripts/run_eval.sh`), 실기기 평가

## 7. 금지 사항

- 특정 음식 이름을 코드에 추가해서 테스트를 통과시키기(데이터 파일에 넣는 것은 가능)
- 통과시키려고 기대값을 임의로 바꾸기
- `project.pbxproj` 직접 수정(타깃·파일 구성 변경이 필요하면 Xcode에서 하도록 사용자에게 안내)
- `.xcresult` 등 테스트 실행 결과 원본의 커밋(보고서 `.md`만 커밋)
