# AR Piano для iOS (iPhone / iPad)

Нативное AR-приложение для iPhone и iPad на **SwiftUI, RealityKit, ARKit и Apple Vision**. Превращает любой реальный стол перед камерой смартфона в интерактивное пианино с низкой задержкой звука и тактильным откликом.

---

## 📱 Архитектура и технологии на iOS

Приложение использует аппаратные возможности Apple Silicon (Apple Neural Engine + LiDAR):

1. **ARKit & RealityKit (`AR/`):**
   - **`ARSurfaceManager.swift`:** Автоматическое обнаружение горизонтальной плоскости стола (`ARPlaneAnchor.Alignment.horizontal`). Поддержка LiDAR Mesh на iPhone Pro / iPad Pro.
   - **`PianoEntity.swift`:** 3D-модели клавиш с физическими размерами (стандартная октава ~22 см, 2 октавы ~45 см), реалистичной анимацией нажатия клавиши вниз и динамической подсветкой активных нот.

2. **Apple Vision & ANE (`Vision/`):**
   - **`VisionHandPoseTracker.swift`:** Распознавание кистей рук (`VNDetectHumanHandPoseRequest`) с ускорением на нейропроцессоре (Apple Neural Engine). Отслеживание до 2 рук и 10 кончиков пальцев одновременно при 60 FPS.
   - **`OneEuroFilter2D.swift`:** Адаптивная фильтрация дрожания кончиков пальцев без внесения задержки при ударе о поверхность.

3. **Логика детекции касания (`Logic/`):**
   - **`PianoKeyboardModel.swift`:** Математическая модель клавиатуры с правильными пропорциями белых/чёрных клавиш и хит-тестингом в нормализованном пространстве $[0, 1] \times [0, 1]$.
   - **`TapDetector.swift`:** Кинематический детектор удара о стол (скорость движения вниз $v_y$ + резкая остановка), расчет силы удара (**velocity**) и поддержка многопальцевых аккордов.
   - **`MelodyTrainerModel.swift`:** Интерактивное обучение мелодиям («Ode to Joy», «Twinkle Star», «Гамма До-мажор») с подсветкой нужных клавиш прямо в 3D.

4. **Аудиодвижок сверхнизкой задержки (`Audio/`):**
   - **`AudioEngine.swift`:** Построен на `AVAudioEngine` и C-level блоке `AVAudioSourceNode` с буфером ввода-вывода 256 сэмплов (~5.8 мс).
   - Поддержка 3 тембров: **Grand Piano** (обертоны + транзиент молоточка), **Electric Piano** (FM Rhodes), **Warm Synth** (с аналоговым детюном).

5. **Интерфейс SwiftUI (`UI/`):**
   - **`ContentView.swift`:** Современный полупрозрачный интерфейс Glassmorphism поверх камеры: переключение октав (1–3), выбор тембра, регулятор чувствительности, режим обучения и статус AR-трекинга.
   - **`PianoAppCoordinator.swift`:** Центральный контроллер, связывающий видеопоток ARFrame с Vision и звуковым движком.

---

## 🛠 Структура папки `ios_piano/`

```
ios_piano/
├── Package.swift                    # Swift Package Manager манифест
├── README.md                        # Руководство по запуску и архитектуре
├── ARPiano/
│   ├── Resources/
│   │   └── Info.plist               # Разрешения камеры (NSCameraUsageDescription) и ARKit
│   └── Sources/
│       ├── ARPianoApp.swift         # Точка входа SwiftUI App
│       ├── Audio/
│       │   └── AudioEngine.swift    # Низколатентный полифонический синтезатор
│       ├── AR/
│       │   ├── ARSurfaceManager.swift # Детекция плоскости ARKit
│       │   └── PianoEntity.swift    # 3D клавиатура в RealityKit
│       ├── Vision/
│       │   ├── VisionHandPoseTracker.swift # Трекинг рук Apple Vision (ANE)
│       │   └── OneEuroFilter2D.swift       # Фильтр дрожания координат
│       ├── Logic/
│       │   ├── PianoKeyboardModel.swift    # Геометрия и ноты
│       │   ├── TapDetector.swift           # Физика удара и аккорды
│       │   └── MelodyTrainerModel.swift    # Режим обучения
│       └── UI/
│           ├── ContentView.swift    # SwiftUI экран с HUD
│           └── PianoAppCoordinator.swift # Оркестратор кадров и событий
└── Tests/
    └── ARPianoLogicTests.swift      # Unit-тесты логики, геометрии и тапов
```

---

## 📲 Как запустить проект в Xcode на Mac / iPhone

1. Скопируйте папку `ios_piano/` на ваш Mac.
2. В Xcode выберите **File $\rightarrow$ Open** и откройте папку `ios_piano/` (или создайте стандартный проект **iOS App $\rightarrow$ SwiftUI**, перетащив папку `Sources/` и `Info.plist`).
3. Подключите ваш iPhone (поддерживается iPhone XS/XR и новее, iOS 16.0+).
4. В настройках **Signing & Capabilities** выберите вашу учетную запись разработчика (Team / Apple ID).
5. Нажмите **Run (Cmd + R)**.

### Как пользоваться на iPhone:
1. Наведите камеру iPhone на стол перед собой под углом примерно 40–60 градусов.
2. Когда появится надпись *"Surface found! Tap desk to place"*, коснитесь экрана или нажмите кнопку **"Anchor"**, чтобы зафиксировать 3D-пианино на столе.
3. Положите руки над виртуальной клавиатурой и играйте пальцами по столу!
