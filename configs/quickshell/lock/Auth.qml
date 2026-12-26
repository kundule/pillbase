import QtQuick
import Quickshell.Services.Pam

Item {
    id: auth

    property string user: ""
    readonly property bool authenticating: pam.active

    signal failed
    signal succeeded

    property string pendingPassword: ""
    property string lastError: ""

    function submit(password) {
        if (pam.active)
            return;
        auth.lastError = "";
        auth.pendingPassword = password;
        if (pam.start())
            deadline.restart();
        else
            auth.giveUp("could not check the password");
    }

    /** Ends a check that got no answer, so the field takes typing again. Aborting also drops any late answer. */
    function giveUp(why) {
        pam.abort();
        auth.pendingPassword = "";
        auth.lastError = why;
        auth.failed();
    }

    /**
     * A check that hangs, for instance after a suspend, would leave the field disabled for good. Counted from the last
     * sign of life, and longer than the 30 s a fingerprint reader may wait before PAM gets to the password.
     */
    Timer {
        id: deadline
        interval: 40000
        onTriggered: if (pam.active)
            auth.giveUp("no answer, try again")
    }

    PamContext {
        id: pam
        config: "login"
        user: auth.user

        onResponseRequiredChanged: {
            if (responseRequired)
                respond(auth.pendingPassword);
        }

        onPamMessage: {
            deadline.restart();
            if (messageIsError && message.length > 0)
                auth.lastError = message;
        }

        onCompleted: result => {
            deadline.stop();
            auth.pendingPassword = "";
            if (result === PamResult.Success)
                auth.succeeded();
            else
                auth.failed();
        }

        onError: {
            auth.pendingPassword = "";
            auth.failed();
        }
    }
}
