import QtQuick
import qs.modules.common
import qs.modules.common.widgets
import qs.services
import qs.redshiftDisplay as Redshift

Redshift.ProjectionController {
    endpointId: "ii"
    palette: Appearance.m3colors
    bodyFont: Qt.font({ family: Appearance.font.family.main, pixelSize: Appearance.font.pixelSize.normal })
    titleFont: Qt.font({ family: Appearance.font.family.title, pixelSize: Appearance.font.pixelSize.title,
                        weight: Font.DemiBold })
    radius: Appearance.rounding.large
    rowRadius: Appearance.rounding.small
    spacing: Math.max(8, Appearance.sizes.hyprlandGapsOut)
    duration: Math.min(160, Appearance.animationCurves.expressiveEffectsDuration)
    language: Translation.languageCode
    translate: text => Translation.tr(text)
    iconComponent: Component {
        MaterialSymbol {
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            iconSize: 22
        }
    }
}
