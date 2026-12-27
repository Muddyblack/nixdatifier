#pragma once

#include <QColor>
#include <QHash>
#include <QIcon>
#include <QImage>
#include <QMap>
#include <QString>
#include <QStringList>
#include <QSvgRenderer>
#include <array>

// A bounded frame cache. The SVG is rasterized once; rotating frames are built
// lazily and released when work stops. Tooltips never invalidate the artwork.
class TrayIconRenderer {
public:
    static constexpr int FrameCount = 60;
    static constexpr int FrameInterval = 30;
    explicit TrayIconRenderer(const QString &path);
    explicit TrayIconRenderer(const QMap<QString, QString> &styles);
    // name -> path from one styles directory; SVG beats PNG for the same name.
    static QMap<QString, QString> collectStyles(const QString &directory);
    bool isValid() const { return !original.isNull(); }
    bool setVariant(const QString &variant);
    bool setAppearance(const QString &style, const QColor &accent, int updates);
    QIcon frame(int index);
    void releaseAnimationFrames();
    int cachedFrameCount() const;

private:
    static constexpr int Size = 64;
    static constexpr int Scale = 3;
    QImage renderOriginal(const QString &path) const;
    QMap<QString, QString> paths;
    QHash<QString, QImage> originals;
    QString currentVariant;
    QImage original;
    QImage glyph;
    QString style;
    QColor accent;
    int updates = -1;
    std::array<QIcon, FrameCount> frames;
};
