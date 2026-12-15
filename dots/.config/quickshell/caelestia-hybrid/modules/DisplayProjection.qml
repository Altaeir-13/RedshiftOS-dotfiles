import QtQuick
import Quickshell
import Caelestia.Config
import Caelestia.I18n
import qs.components
import qs.services
import qs.redshiftDisplay as Redshift

Redshift.ProjectionController {
    endpointId: "ch"
    id: root
    Tokens.screen: root.projectionScreen || (Quickshell.screens[0]?.name ?? "")
    palette: Colours.palette
    bodyFont: Tokens.font.body.medium
    titleFont: Tokens.font.title.medium
    radius: Tokens.screen ? Tokens.rounding.extraLarge : 24
    rowRadius: Tokens.screen ? Tokens.rounding.large : 16
    spacing: Tokens.screen ? Tokens.spacing.small : 8
    duration: Tokens.anim.durations.expressiveFastEffects
    translate: text => Tr.tr(text)
    iconComponent: Component {
        MaterialIcon {
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            fontStyle: Tokens.font.icon.medium
        }
    }
}
